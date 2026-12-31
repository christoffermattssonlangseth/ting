//! Discovery is anonymous. A missing guessed path (404) is normal here.
//! Once added, the site's list and article requests share the usual 4xx pause.

use super::*;
use url::Url;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum SiteKind {
    Feed,
    Page,
}

#[derive(Clone, Debug, Eq, PartialEq, Hash, Serialize, Deserialize, uniffi::Record)]
#[serde(rename_all = "camelCase")]
pub struct Site {
    pub id: String,
    pub name: String,
    /// The page (or direct feed) the reader added, after redirects.
    pub url: String,
    /// The discovered feed, or the page itself.
    pub list_url: String,
    pub kind: SiteKind,
    pub on: bool,
    pub login: bool,
}

/// Sites that go together, added and turned on with one tap. Off until then.
struct Group {
    id: &'static str,
    name: &'static str,
    /// (site id, name, home, feed): the ids are fixed, so two devices add the same site.
    sites: &'static [(&'static str, &'static str, &'static str, &'static str)],
}

const GROUPS: [Group; 1] = [Group {
    id: "ai",
    name: "AI",
    sites: &[
        (
            "ai-normaltech",
            "AI as Normal Technology",
            "https://www.normaltech.ai/",
            "https://www.normaltech.ai/feed",
        ),
        (
            "ai-oneusefulthing",
            "One Useful Thing",
            "https://www.oneusefulthing.org/",
            "https://www.oneusefulthing.org/feed",
        ),
        (
            "ai-hyperdimensional",
            "Hyperdimensional",
            "https://www.hyperdimensional.co/",
            "https://www.hyperdimensional.co/feed",
        ),
        (
            "ai-techpolicypress",
            "Tech Policy Press",
            "https://www.techpolicy.press/",
            "https://www.techpolicy.press/rss/feed.xml",
        ),
    ],
}];

/// A group as Sources shows it.
#[derive(Clone, Debug, Eq, PartialEq, uniffi::Record)]
pub struct SourceGroup {
    pub id: String,
    pub name: String,
    /// its sites' names
    pub sites: Vec<String>,
    /// how many of them are added and on
    pub on: u32,
}

fn same_list(a: &str, b: &str) -> bool {
    webmeta::url_key(a) == webmeta::url_key(b)
}

fn public_url(raw: &str) -> Option<Url> {
    let mut url = Url::parse(raw).ok()?;
    url.set_fragment(None);
    (matches!(url.scheme(), "http" | "https")
        && url.has_host()
        && !feeds::has_credentials(url.as_str()))
    .then_some(url)
}

fn final_url(page: &ConditionalPage, requested: &Url) -> Result<Url> {
    if page.url.is_empty() {
        return Ok(requested.clone());
    }
    public_url(&page.url)
        .ok_or_else(|| CoreError::Invalid("Invalid or private site address".into()))
}

fn discover(fetcher: &dyn Fetcher, input: &str) -> Result<Site> {
    let url = feeds::normalize_address(input)
        .and_then(|s| public_url(&s))
        .ok_or_else(|| CoreError::Invalid("Enter a web address without credentials.".into()))?;
    let page = fetcher.fetch(url.as_str(), "", "", PAGE_LIMIT)?;
    let home = final_url(&page, &url)?;
    let make = |kind, list_url: &Url, title: String| Site {
        id: uuid::Uuid::new_v4().to_string(),
        name: if title.trim().is_empty() {
            home.host_str().unwrap().trim_start_matches("www.").into()
        } else {
            title
        },
        url: home.to_string(),
        list_url: list_url.to_string(),
        kind,
        on: true,
        login: false,
    };
    if let Some(feed) = parse_feed(&page.body, home.as_str()) {
        return Ok(make(SiteKind::Feed, &home, feed.title));
    }
    let html = String::from_utf8_lossy(&page.body);
    let named = feeds::feed_links(&html, home.as_str());
    let guesses = ["/feed", "/rss", "/rss.xml", "/atom.xml"]
        .into_iter()
        .map(|p| home.join(p).unwrap().to_string());
    let mut tried = HashSet::from([home.clone()]);
    for raw in named.into_iter().take(4).chain(guesses) {
        let Some(candidate) = public_url(&raw) else {
            continue;
        };
        if !tried.insert(candidate.clone()) {
            continue;
        }
        let answer = match fetcher.fetch(candidate.as_str(), "", "", Duration::from_secs(8)) {
            Ok(p) => p,
            Err(CoreError::Network(m))
                if refused(&m) && !m.ends_with("404") && !m.ends_with("410") =>
            {
                return Err(CoreError::Network(m))
            }
            Err(_) => continue,
        };
        let Ok(at) = final_url(&answer, &candidate) else {
            continue;
        };
        if let Some(feed) = parse_feed(&answer.body, at.as_str()) {
            return Ok(make(SiteKind::Feed, &at, feed.title));
        }
    }
    let doc = html::parse(&html);
    let title = doc
        .root()
        .first_descendant("title")
        .map(|n| html::decode(&n.plain()))
        .unwrap_or_default();
    Ok(make(SiteKind::Page, &home, title))
}

impl Site {
    pub(super) fn candidates(&self, body: &[u8], at: &str) -> Option<Vec<Candidate>> {
        match self.kind {
            SiteKind::Feed => Some(
                parse_feed(body, at)?
                    .entries
                    .into_iter()
                    .filter(|e| public_url(&e.link).is_some())
                    .map(|e| Candidate {
                        title: e.title,
                        link: e.link,
                        authors: e.authors,
                        published: e.published,
                        summary: e.summary,
                        doi: e.doi,
                        need: Need::Free,
                        ..Default::default()
                    })
                    .collect(),
            ),
            SiteKind::Page => {
                let base = public_url(at)?;
                let doc = html::parse(&String::from_utf8_lossy(body));
                let mut seen = HashSet::from([webmeta::url_key(at)]);
                let mut out = vec![];
                for a in doc.root().descendants("a") {
                    let Some(link) = a.attr("href").and_then(|h| base.join(h).ok()) else {
                        continue;
                    };
                    if link.host() != base.host()
                        || public_url(link.as_str()).is_none()
                        || !article_path(link.path())
                    {
                        continue;
                    }
                    let link = webmeta::clean_url(link.as_str());
                    if seen.insert(webmeta::url_key(&link)) {
                        out.push(Candidate {
                            link,
                            title: a.plain(),
                            need: Need::Free,
                            ..Default::default()
                        });
                    }
                }
                Some(out)
            }
        }
    }
}

fn article_path(path: &str) -> bool {
    let slug = path.trim_end_matches('/').rsplit('/').next().unwrap_or("");
    re!(r"/i/[A-Za-z0-9_-]+(?:/|$)").is_match(path)
        || (slug.len() >= 16 && slug.split(['-', '_']).filter(|s| !s.is_empty()).count() >= 3)
}

impl Feed {
    pub(super) fn add_site_with(&self, fetcher: &dyn Fetcher, url: &str) -> Result<Site> {
        let site = discover(fetcher, url)?;
        let _guard = self.lock.lock().unwrap();
        change(&self.files, |s| {
            if let Some(existing) = s
                .sites
                .iter()
                .find(|x| webmeta::url_key(&x.list_url) == webmeta::url_key(&site.list_url))
            {
                return existing.clone();
            }
            s.sites.push(site.clone());
            site
        })
    }

    fn groups(&self) -> Vec<SourceGroup> {
        let state = self.state();
        GROUPS
            .iter()
            .map(|g| SourceGroup {
                id: g.id.into(),
                name: g.name.into(),
                sites: g.sites.iter().map(|s| s.1.into()).collect(),
                on: g
                    .sites
                    .iter()
                    .filter(|(_, _, _, list)| {
                        state
                            .sites
                            .iter()
                            .any(|x| x.on && same_list(&x.list_url, list))
                    })
                    .count() as u32,
            })
            .collect()
    }

    /// On: adds the sites that aren't there (one the reader added already is used as it is) and
    /// turns them on. Off: turns them off, keeping them in the reader's sites.
    fn turn_group(&self, id: &str, on: bool) -> Result<()> {
        let group = GROUPS
            .iter()
            .find(|g| g.id == id)
            .ok_or_else(|| CoreError::NotFound(id.into()))?;
        let _guard = self.lock.lock().unwrap();
        let ids = change(&self.files, |s| {
            let mut ids = vec![];
            for (id, name, url, list_url) in group.sites {
                match s.sites.iter().find(|x| same_list(&x.list_url, list_url)) {
                    Some(x) if x.on != on => ids.push(x.id.clone()),
                    Some(_) => {}
                    None if on => {
                        s.sites.push(Site {
                            id: (*id).into(),
                            name: (*name).into(),
                            url: (*url).into(),
                            list_url: (*list_url).into(),
                            kind: SiteKind::Feed,
                            on: false,
                            login: false,
                        });
                        ids.push((*id).into());
                    }
                    None => {}
                }
            }
            ids
        })?;
        for id in ids {
            set_source(&self.files, &id, on)?;
        }
        Ok(())
    }

    fn update_site(&self, id: &str, login: Option<bool>) -> Result<()> {
        let _guard = self.lock.lock().unwrap();
        let state = self.state();
        let Some(site) = state.sites.iter().find(|site| site.id == id) else {
            return Err(CoreError::NotFound(id.into()));
        };
        if login == Some(site.login) {
            return Ok(());
        }
        let mut local = LocalState::read(&self.files);
        local
            .validators
            .remove(&Source::User(site).cache_key(&site.list_url));
        if login.is_none() {
            local.paused_until.remove(id);
        }
        local.save(&self.files)?;
        change(&self.files, |s| {
            if let Some(login) = login {
                if let Some(site) = s.sites.iter_mut().find(|x| x.id == id) {
                    site.login = login;
                }
            } else {
                s.sites.retain(|x| x.id != id);
            }
            let prefix = format!("{id}:");
            s.checked.retain(|key, _| !key.starts_with(&prefix));
            if login == Some(true) {
                // Already free pieces stay visible. The next look can retry
                // rejected pages without spending its budget on the free ones.
                for item in s.items.iter_mut().filter(|x| x.source == id) {
                    item.subscription = true;
                }
            } else {
                // On logout, check access again before redisplaying a piece.
                // Keep dismissed keys in shown, including across removal.
                let current: HashSet<_> = s
                    .items
                    .iter()
                    .filter(|x| x.source == id)
                    .map(|x| &x.key)
                    .collect();
                s.shown.retain(|key| !current.contains(key));
                s.items.retain(|x| x.source != id);
            }
        })
    }
}

#[uniffi::export]
impl Feed {
    /// Discover a source now. Its pieces arrive on the next run.
    pub fn add_site(&self, url: String) -> Result<Site> {
        self.add_site_with(&NetFetcher, &url)
    }

    pub fn list_sites(&self) -> Vec<Site> {
        self.state().sites
    }

    /// Ready-made groups of sites (AI), off until turned on.
    pub fn list_groups(&self) -> Vec<SourceGroup> {
        self.groups()
    }

    /// A whole group on or off. Its pieces arrive on the next run.
    pub fn set_group(&self, id: String, on: bool) -> Result<()> {
        self.turn_group(&id, on)
    }

    pub fn remove_site(&self, id: String) -> Result<()> {
        self.update_site(&id, None)
    }

    pub fn set_login(&self, id: String, login: bool) -> Result<()> {
        self.update_site(&id, Some(login))
    }

    /// The app keeps the cookies. Pass nil to detach the provider.
    pub fn set_cookie_source(&self, source: Option<Arc<dyn CookieSource>>) {
        *self.cookies.lock().unwrap() = source;
    }
}
