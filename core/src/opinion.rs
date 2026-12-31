//! Ting's built-in opinion sources and the sites the reader adds.
//!
//! | Source | Where its pieces are listed | Which are kept |
//! |---|---|---|
//! | The Guardian | its Opinion feed (commentisfree/rss) | all (no paywall); no videos or cartoons |
//! | Fokus | its WordPress posts in the opinion categories (debatt, krönika, opinion, kommentar, sticket, synvinkel, repliker, Hakelius dagbok) | only pieces whose page says `"isAccessibleForFree": true` |
//! | Di | the links on di.se/debatt/ and the editorials (/ledare/) in di.se/rss | the same free check |
//! | NRK Ytring | its Ytring feed | all (free) |
//! | VG | the /nyheter/ links on vg.no/meninger | unless the page says `"isAccessibleForFree": false` |
//! | Aftenposten | its Meninger feed | only pieces whose page says `"isAccessibleForFree": true` |
//! | SvD | the pieces svd.se/ledare and svd.se/debatt mark as free | unless the page says `"isAccessibleForFree": false` |
//! | Aftonbladet | its Ledare and Debatt feeds | all (free) |
//! | Nature | its lists of Comment, World View and Editorial pieces | all (free) |
//! | Science | its table of contents feed: Editorial, Perspective, Policy Forum, Expert Voices | all, marked "may need access" |
//! | Cell | its current issue feed: the Leading Edge pieces (Commentary, Perspective, Preview, Voices, Editorial, Essay) | all, marked "may need access" |
//!
//! A look runs once a day or on demand. Incomplete lists lose their validators so
//! the next look can finish checking pages. The app adds a DOI or web page to the
//! library, then calls Feed::filed to tag it. Cookies live only in the app.

use crate::fetch::{CookieSource, SiteFetcher, Transport};
use lunta_core::convert::{html, xml};
use lunta_core::foryou::feeds::{
    self, excerpt, item_key, parse_date, parse_feed, Fetcher, NetFetcher,
};
use lunta_core::foryou::state::{read_to_change, write_atomic, FeedValidators, Files, ForYouState};
use lunta_core::foryou::time::{self, iso};
use lunta_core::metadata::ConditionalPage;
use lunta_core::model::{CoreError, PaperMeta, Result};
use lunta_core::webarticle::join_url;
use lunta_core::{webmeta, Library};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

const FILE: &str = "ting.json";

// Validators can identify a device. Keep them, pauses and diagnostics out of the library.
#[derive(Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct LocalState {
    validators: HashMap<String, FeedValidators>,
    paused_until: HashMap<String, i64>,
    problem: String,
}

impl LocalState {
    fn read(files: &Files) -> Self {
        std::fs::read(files.local.join("ting-local.json"))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    fn save(&self, files: &Files) -> Result<()> {
        let data = serde_json::to_vec(self).map_err(|e| CoreError::Invalid(e.to_string()))?;
        write_atomic(&files.local.join("ting-local.json"), &data)
    }
}

/// Pieces from the last this many days.
pub const WINDOW_DAYS: i64 = 10;
pub const PER_SOURCE: usize = 40;
pub const MAX_ITEMS: usize = 240;
/// Keys remembered as offered, and pages remembered as looked at.
const SHOWN_MAX: usize = 4000;
const CHECKED_MAX: usize = 4000;

/// Pages opened at most in one look per site (Di, VG, Aftenposten), and the pause between them.
pub const DI_CHECKS: usize = 8;
pub const DI_PAUSE: Duration = Duration::from_secs(3);
/// Fokus's (its list has 20).
pub const FOKUS_CHECKS: usize = 20;
const FOKUS_PAUSE: Duration = Duration::from_secs(1);
/// Cell's (only pieces the feed gives no kind for).
pub const CELL_CHECKS: usize = 6;
const CELL_PAUSE: Duration = Duration::from_secs(1);

const LIST_LIMIT: Duration = Duration::from_secs(20);
const PAGE_LIMIT: Duration = Duration::from_secs(15);

pub const GUARDIAN_FEED: &str = "https://www.theguardian.com/uk/commentisfree/rss";
/// Fokus's opinion categories: debatt, krönika, opinion, kommentar, sticket, synvinkel, repliker,
/// hakelius-dagbok. (`date_gmt` beside the spec's fields: `date` is Stockholm time without a zone.)
pub const FOKUS_POSTS: &str = "https://www.fokus.se/wp-json/wp/v2/posts?per_page=20&categories=41,36,4568,2004,6946,42,227,6535&_fields=link,title,date,date_gmt,excerpt";
pub const DI_DEBATT: &str = "https://www.di.se/debatt/";
pub const DI_RSS: &str = "https://www.di.se/rss";
pub const NRK_FEED: &str = "https://www.nrk.no/ytring.rss";
pub const VG_MENINGER: &str = "https://www.vg.no/meninger";
pub const AFTENPOSTEN_FEED: &str = "https://www.aftenposten.no/rss/?kat=meninger";
pub const SVD_LISTS: [&str; 2] = ["https://www.svd.se/ledare", "https://www.svd.se/debatt"];
pub const AFTONBLADET_FEEDS: [&str; 2] = [
    "https://rss.aftonbladet.se/rss2/small/pages/sections/ledare/",
    "https://rss.aftonbladet.se/rss2/small/pages/sections/debatt/",
];
pub const NATURE_LISTS: [&str; 3] = [
    "https://www.nature.com/nature/articles?type=comment",
    "https://www.nature.com/nature/articles?type=world-view",
    "https://www.nature.com/nature/articles?type=editorial",
];
pub const SCIENCE_FEED: &str =
    "https://www.science.org/action/showFeed?type=etoc&feed=rss&jc=science";
pub const CELL_FEED: &str = "https://www.cell.com/cell/current.rss";

/// Science's kinds of piece that are opinion.
pub const SCIENCE_KINDS: [&str; 4] = ["Editorial", "Perspective", "Policy Forum", "Expert Voices"];
/// Cell's: its Leading Edge section (a Preview is a short comment on a paper in the issue).
pub const CELL_KINDS: [&str; 7] = [
    "Commentary",
    "Perspective",
    "Leading Edge",
    "Preview",
    "Voices",
    "Editorial",
    "Essay",
];

macro_rules! re {
    ($p:expr) => {{
        static RE: OnceLock<Regex> = OnceLock::new();
        RE.get_or_init(|| Regex::new($p).unwrap())
    }};
}

fn is_false(b: &bool) -> bool {
    !*b
}

// ---- the sources ----
mod sites;
pub use sites::{Site, SiteKind, SourceGroup};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(crate) enum Source<'a> {
    Guardian,
    Fokus,
    Di,
    Nrk,
    Vg,
    Aftenposten,
    Svd,
    Aftonbladet,
    Nature,
    Science,
    Cell,
    User(&'a Site),
}

impl<'a> Source<'a> {
    pub const ALL: [Source<'static>; 11] = [
        Source::Guardian,
        Source::Fokus,
        Source::Di,
        Source::Nrk,
        Source::Vg,
        Source::Aftenposten,
        Source::Svd,
        Source::Aftonbladet,
        Source::Nature,
        Source::Science,
        Source::Cell,
    ];

    pub fn id(self) -> &'a str {
        match self {
            Source::Guardian => "guardian",
            Source::Fokus => "fokus",
            Source::Di => "di",
            Source::Nrk => "nrk",
            Source::Vg => "vg",
            Source::Aftenposten => "aftenposten",
            Source::Svd => "svd",
            Source::Aftonbladet => "aftonbladet",
            Source::Nature => "nature",
            Source::Science => "science",
            Source::Cell => "cell",
            Source::User(site) => &site.id,
        }
    }

    /// As the list names it (and the tag a piece read is given).
    pub fn name(self) -> &'a str {
        match self {
            Source::Guardian => "The Guardian",
            Source::Fokus => "Fokus",
            Source::Di => "Di",
            Source::Nrk => "NRK Ytring",
            Source::Vg => "VG",
            Source::Aftenposten => "Aftenposten",
            Source::Svd => "SvD",
            Source::Aftonbladet => "Aftonbladet",
            Source::Nature => "Nature",
            Source::Science => "Science",
            Source::Cell => "Cell",
            Source::User(site) => &site.name,
        }
    }

    /// The settings' line under its name.
    pub fn about(self) -> &'a str {
        match self {
            Source::Guardian => "Opinion and columns",
            Source::Fokus => "Free debate, columns and comment only",
            Source::Di => "Free debate pieces and editorials only",
            Source::Nrk => "Columns, debate and comment",
            Source::Vg => "Free opinion pieces only",
            Source::Aftenposten => "Free comment, editorials, columns and debate only",
            Source::Svd => "Free editorials and debate only (most are for subscribers)",
            Source::Aftonbladet => "Editorials and debate",
            Source::Nature => "Comment, World View and editorials",
            Source::Science => {
                "Editorials, Perspectives, Policy Forum, Expert Voices (may need access)"
            }
            Source::Cell => "Leading Edge: commentary, perspectives, previews (may need access)",
            Source::User(site) => &site.url,
        }
    }

    /// Its pieces may need a subscription or your institution's access.
    pub fn may_need_access(self) -> bool {
        matches!(self, Source::Science | Source::Cell)
    }

    /// The lists to ask, and to forget the validators for when switched back on.
    fn lists(self) -> Vec<&'a str> {
        match self {
            Source::Guardian => vec![GUARDIAN_FEED],
            Source::Fokus => vec![FOKUS_POSTS],
            Source::Di => vec![DI_DEBATT, DI_RSS],
            Source::Nrk => vec![NRK_FEED],
            Source::Vg => vec![VG_MENINGER],
            Source::Aftenposten => vec![AFTENPOSTEN_FEED],
            Source::Svd => SVD_LISTS.to_vec(),
            Source::Aftonbladet => AFTONBLADET_FEEDS.to_vec(),
            Source::Nature => NATURE_LISTS.to_vec(),
            Source::User(site) => vec![&site.list_url],
            Source::Science => vec![SCIENCE_FEED],
            Source::Cell => vec![CELL_FEED],
        }
    }

    fn login(self) -> bool {
        matches!(self, Source::User(site) if site.login)
    }

    // A user site can overlap a built-in or another feed with different access rules.
    fn cache_key(self, key: &str) -> String {
        match self {
            Source::User(site) => format!("{}:{}:{key}", site.id, site.login),
            _ => key.to_string(),
        }
    }

    fn pauses_on_refusal(self) -> bool {
        matches!(
            self,
            Source::Di | Source::Vg | Source::Aftenposten | Source::Svd | Source::User(_)
        )
    }
}

// ---- the file ----

/// A piece in the list.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct OpinionItem {
    /// the DOI's key (a paper), else "url:" and the link's ([`feeds::item_key`])
    pub key: String,
    /// the source's id ("guardian")
    pub source: String,
    pub title: String,
    pub link: String,
    /// "2026-12-24" (UTC), "" when unknown
    pub date: String,
    #[serde(with = "iso::opt", skip_serializing_if = "Option::is_none")]
    pub published: Option<i64>,
    pub authors: Vec<String>,
    pub summary: String,
    pub doi: String,
    /// what kind of piece ("Comment", "Perspective", "Krönika"), "" when unknown
    pub kind: String,
    #[serde(skip_serializing_if = "is_false")]
    pub may_need_access: bool,
    #[serde(skip_serializing_if = "is_false")]
    pub subscription: bool,
    #[serde(with = "iso")]
    pub found: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub in_library: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

/// A page opened once: whether its piece was kept (free to read; an opinion piece).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct PageCheck {
    pub kept: bool,
    #[serde(with = "iso")]
    pub at: i64,
}

/// ting.json.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct OpinionState {
    /// Built-in sources turned off (all are on at first).
    pub off: Vec<String>,
    pub sites: Vec<Site>,
    #[serde(with = "iso::opt", skip_serializing_if = "Option::is_none")]
    pub last_run: Option<i64>,
    /// newest first (those of sources turned off are kept, not shown)
    pub items: Vec<OpinionItem>,
    /// keys already offered (never offered twice)
    pub shown: Vec<String>,
    /// Pages checked by URL key, scoped to the site and access mode for user sites.
    pub checked: BTreeMap<String, PageCheck>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl OpinionState {
    fn sources(&self) -> impl Iterator<Item = Source<'_>> {
        Source::ALL
            .into_iter()
            .chain(self.sites.iter().map(Source::User))
    }

    fn source(&self, id: &str) -> Option<Source<'_>> {
        self.sources().find(|src| src.id() == id)
    }

    fn is_on(&self, s: Source) -> bool {
        match s {
            Source::User(site) => site.on,
            _ => !self.off.iter().any(|x| x == s.id()),
        }
    }
}

fn path(files: &Files) -> PathBuf {
    files.library.join(FILE)
}

pub fn read(files: &Files) -> OpinionState {
    std::fs::read_to_string(path(files))
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default()
}

/// Re-reads the file, changes it and writes it back (another device may have written since).
fn change<T>(files: &Files, f: impl FnOnce(&mut OpinionState) -> T) -> Result<T> {
    // not `read`: a placeholder or half-synced file would be written back as nothing at all
    let mut s: OpinionState = read_to_change(&path(files))?;
    let out = f(&mut s);
    let data = serde_json::to_vec_pretty(&s).map_err(|e| CoreError::Invalid(e.to_string()))?;
    write_atomic(&path(files), &data)?;
    Ok(out)
}

// ---- reading the lists ----

/// What a piece's page must be opened for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Need {
    /// nothing: the list says enough
    #[default]
    Nothing,
    /// whether it is free to read (Fokus, Di, VG, Aftenposten)
    Free,
    /// what kind of piece it is (Cell, when its feed doesn't say)
    Kind,
}

/// A piece as a list gives it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Candidate {
    pub title: String,
    pub link: String,
    pub published: Option<i64>,
    pub authors: Vec<String>,
    pub summary: String,
    pub doi: String,
    pub kind: String,
    pub need: Need,
}

fn collapse(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn text_of(html_text: &str) -> String {
    html::parse(html_text).root().plain()
}

/// The Guardian's Opinion feed: its pieces, without the videos, cartoons and podcasts, and the
/// writer's name taken off the title ("… | Polly Toynbee").
pub fn parse_guardian(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let feed = parse_feed(body, url)?;
    let out = feed
        .entries
        .into_iter()
        .filter(|e| {
            ![
                "/video/",
                "/picture/",
                "/audio/",
                "/gallery/",
                "/ng-interactive/",
            ]
            .iter()
            .any(|x| e.link.contains(x))
        })
        .map(|e| {
            let mut title = e.title.clone();
            if let Some((t, who)) = title.rsplit_once(" | ") {
                if e.authors.is_empty()
                    || e.authors
                        .iter()
                        .any(|a| who.contains(a.as_str()) || a.contains(who.trim()))
                {
                    title = t.trim().to_string();
                }
            }
            let authors = if e.authors.is_empty() {
                e.title
                    .rsplit_once(" | ")
                    .map(|x| vec![x.1.trim().to_string()])
                    .unwrap_or_default()
            } else {
                e.authors
            };
            Candidate {
                title,
                link: e.link,
                published: e.published,
                authors,
                summary: e.summary,
                doi: String::new(),
                kind: String::new(),
                need: Need::Nothing,
            }
        })
        .collect();
    Some(out)
}

/// A piece's kind from where Fokus files it ("/kronika/…").
fn fokus_kind(link: &str) -> String {
    let seg = link
        .split("://")
        .nth(1)
        .unwrap_or(link)
        .split('/')
        .nth(1)
        .unwrap_or("");
    match seg {
        "debatt" => "Debatt",
        "kronika" => "Krönika",
        "opinion" => "Opinion",
        "kommentar" => "Kommentar",
        "sticket" => "Sticket",
        "synvinkel" => "Synvinkel",
        "repliker" => "Replik",
        "hakelius-dagbok" => "Hakelius dagbok",
        _ => "",
    }
    .to_string()
}

/// Fokus's posts (WordPress's JSON): each to be opened once for whether it is free.
pub fn parse_fokus(body: &[u8]) -> Option<Vec<Candidate>> {
    let posts: Vec<Value> = serde_json::from_slice(body).ok()?;
    let rendered = |p: &Value, k: &str| {
        p.get(k)
            .and_then(|v| v.get("rendered").or(Some(v)))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string()
    };
    let mut out = vec![];
    for p in &posts {
        let link = p
            .get("link")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        let title = text_of(&rendered(p, "title"));
        if !feeds::is_web_link(&link) || title.is_empty() {
            continue;
        }
        // date_gmt is UTC; date alone is Stockholm's time (taken as CET)
        let published = match p
            .get("date_gmt")
            .and_then(Value::as_str)
            .and_then(parse_date)
        {
            Some(t) => Some(t),
            None => p
                .get("date")
                .and_then(Value::as_str)
                .and_then(parse_date)
                .map(|t| t - time::HOUR_MS),
        };
        out.push(Candidate {
            kind: fokus_kind(&link),
            title,
            published,
            summary: excerpt(&rendered(p, "excerpt")),
            link,
            need: Need::Free,
            ..Default::default()
        });
    }
    Some(out)
}

/// The editorials in Di's feed (/ledare/), each to be opened once for whether it is free.
pub fn parse_di_rss(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let feed = parse_feed(body, url)?;
    Some(
        feed.entries
            .into_iter()
            .filter(|e| e.link.contains("di.se/ledare/"))
            .map(|e| Candidate {
                title: e.title,
                link: e.link,
                published: e.published,
                authors: e.authors,
                summary: e.summary,
                kind: "Ledare".into(),
                need: Need::Free,
                ..Default::default()
            })
            .collect(),
    )
}

/// The debate pieces di.se/debatt/ links to (`href="/debatt/<slug>/"`), in page order, once
/// each; a slug of fewer than three words is the section's own page ("om-debatt"), not a piece.
pub fn di_debatt_links(page_html: &str, page_url: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    for c in
        re!(r#"href="((?:https://www\.di\.se)?/debatt/([a-z0-9-]+)/)""#).captures_iter(page_html)
    {
        if c[2].matches('-').count() < 2 {
            continue;
        }
        let u = join_url(page_url, &c[1]);
        if !out.contains(&u) {
            out.push(u);
        }
    }
    out
}

/// A kind at the start of an NRK feed title or a VG page title. Leave other colons alone.
fn norwegian_title(title: &str) -> (&str, &str) {
    match title.split_once(':') {
        Some((k @ ("Kronikk" | "Debatt" | "Kommentar" | "Korrespondentbrev" | "Leder"), t))
            if !t.trim().is_empty() =>
        {
            (k, t.trim())
        }
        _ => ("", title),
    }
}

/// NRK Ytring's feed: the kind, when given, is at the start of the title. Only RSS items
/// are read by parse_feed, so the channel's own image ("NRK logo") is left out.
pub fn parse_nrk(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let feed = parse_feed(body, url)?;
    Some(
        feed.entries
            .into_iter()
            .map(|e| {
                let (kind, title) = norwegian_title(&e.title);
                Candidate {
                    title: title.into(),
                    link: e.link,
                    published: e.published,
                    authors: e.authors,
                    summary: e.summary,
                    kind: kind.into(),
                    need: Need::Nothing,
                    ..Default::default()
                }
            })
            .collect(),
    )
}

/// VG files its opinion pieces under /nyheter/. Take each link once, in page order.
pub fn vg_meninger_links(page_html: &str, page_url: &str) -> Vec<String> {
    let mut out = vec![];
    for c in re!(
        r#"href="((?:https://www\.vg\.no)?/nyheter/i/[a-zA-Z0-9]+/[^/"?#\s]+)/?(?:[?#][^"]*)?""#
    )
    .captures_iter(page_html)
    {
        let u = join_url(page_url, &c[1]);
        if !out.contains(&u) {
            out.push(u);
        }
    }
    out
}

/// Aftenposten gives the kind in the link (`/meninger/kommentar/i/…`).
pub fn parse_aftenposten(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let feed = parse_feed(body, url)?;
    let mut out = vec![];
    for e in feed.entries {
        let link = webmeta::clean_url(&e.link);
        let Some(path) = link.strip_prefix("https://www.aftenposten.no/meninger/") else {
            continue;
        };
        let Some((section, _)) = path.split_once("/i/") else {
            continue;
        };
        let kind = match section {
            "kommentar" => "Kommentar",
            "leder" => "Leder",
            "kronikk" => "Kronikk",
            "debatt" => "Debatt",
            _ => continue,
        };
        out.push(Candidate {
            title: e.title,
            link,
            published: e.published,
            authors: e.authors,
            summary: e.summary,
            kind: kind.into(),
            need: Need::Free,
            ..Default::default()
        });
    }
    Some(out)
}

/// The pieces svd.se/ledare and svd.se/debatt mark as free (`data-track-access-level="Free"`), in
/// page order, once each. Paid ones are never opened.
pub fn parse_svd(page_html: &str, page_url: &str) -> Vec<Candidate> {
    let kind = if page_url.contains("/debatt") {
        "Debatt"
    } else {
        "Ledare"
    };
    let mut out: Vec<Candidate> = vec![];
    for a in html::parse(page_html).root().all(|n| n.name() == "a") {
        if a.attr("data-track-access-level") != Some("Free") {
            continue;
        }
        let link = webmeta::clean_url(&join_url(page_url, a.attr("href").unwrap_or_default()));
        if !link.starts_with("https://www.svd.se/a/") || out.iter().any(|c| c.link == link) {
            continue;
        }
        out.push(Candidate {
            title: collapse(a.attr("data-track-name").unwrap_or_default()),
            link,
            kind: kind.into(),
            need: Need::Free,
            ..Default::default()
        });
    }
    out
}

/// Aftonbladet's Ledare and Debatt feeds; the link gives the kind (`/ledare/a/…`).
pub fn parse_aftonbladet(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let feed = parse_feed(body, url)?;
    Some(
        feed.entries
            .into_iter()
            .filter_map(|e| {
                let link = webmeta::clean_url(&e.link);
                let path = link.strip_prefix("https://www.aftonbladet.se/")?;
                let kind = match path.split_once("/a/")?.0 {
                    "ledare" => "Ledare",
                    "debatt" => "Debatt",
                    _ => return None,
                };
                let title = collapse(&e.title);
                (!title.is_empty()).then(|| Candidate {
                    title,
                    link,
                    published: e.published,
                    authors: e.authors,
                    summary: e.summary,
                    kind: kind.into(),
                    ..Default::default()
                })
            })
            .collect(),
    )
}

/// Nature's list of Comment (World View, Editorial) pieces: each card's title, link, DOI
/// (10.1038/d41586-…), kind, date, writers and summary.
pub fn parse_nature(page_html: &str, page_url: &str) -> Vec<Candidate> {
    let doc = html::parse(page_html);
    let mut out: Vec<Candidate> = vec![];
    for card in doc.root().all(|n| n.name() == "article") {
        let Some(a) = card.first(|n| {
            n.name() == "a"
                && n.attr("href")
                    .is_some_and(|h| h.contains("/articles/d41586-"))
        }) else {
            continue;
        };
        let href = a.attr("href").unwrap_or("");
        let link = join_url(page_url, href.split(['?', '#']).next().unwrap_or(href));
        let id = link.rsplit('/').next().unwrap_or("").to_string();
        let title = collapse(&a.plain());
        if title.is_empty() || out.iter().any(|c| c.link == link) {
            continue;
        }
        let kind = card
            .first(|n| n.has_class("c-meta__type"))
            .map(|n| collapse(&n.plain()))
            .unwrap_or_default();
        let published = card
            .first(|n| n.name() == "time")
            .and_then(|t| t.attr("datetime"))
            .and_then(parse_date);
        let summary = card
            .first(|n| n.attr("itemprop") == Some("description"))
            .map(|n| excerpt(&n.plain()))
            .unwrap_or_default();
        let authors: Vec<String> = card
            .all(|n| n.attr("itemprop") == Some("creator"))
            .into_iter()
            .map(|n| collapse(&n.plain()))
            .filter(|x| !x.is_empty())
            .collect();
        out.push(Candidate {
            title,
            doi: format!("10.1038/{id}"),
            link,
            published,
            authors,
            summary,
            kind,
            need: Need::Nothing,
        });
    }
    out
}

/// A journal's link without the feed's tracking ("?af=R", "?rss=yes").
fn clean_link(link: &str) -> String {
    let l = re!(r"[?&](af=R|rss=yes)$").replace(link, "").to_string();
    l.replace("/doi/abs/10.", "/doi/10.")
}

// Readerkit's FeedEntry omits dc:type/prism:section. Join by link because
// parse_feed filters and sorts entries before returning them.
fn journal_entries(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let feed = parse_feed(body, url)?;
    let doc = xml::parse(body).ok()?;
    let mut kinds = HashMap::new();
    for item in doc.root().all(|n| matches!(n.name(), "item" | "entry")) {
        let kind = ["type", "section"]
            .into_iter()
            .filter_map(|k| item.child(k))
            .map(|n| n.plain())
            .find(|s| !s.is_empty())
            .unwrap_or_default();
        for link in item.children_named("link") {
            let href = link
                .attr("href")
                .map(str::to_string)
                .unwrap_or_else(|| link.plain());
            if !href.is_empty() {
                kinds.insert(join_url(url, &href), kind.clone());
            }
        }
    }
    Some(
        feed.entries
            .into_iter()
            .map(|e| Candidate {
                kind: kinds.get(&e.link).cloned().unwrap_or_default(),
                link: clean_link(&e.link),
                title: e.title,
                published: e.published,
                authors: e.authors,
                summary: e.summary,
                doi: e.doi,
                need: Need::Nothing,
            })
            .collect(),
    )
}

fn parse_science(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let mut entries = journal_entries(body, url)?;
    entries.retain(|e| SCIENCE_KINDS.iter().any(|k| e.kind.eq_ignore_ascii_case(k)));
    for e in &mut entries {
        if e.summary.starts_with("Science, Volume") {
            e.summary.clear();
        }
    }
    Some(entries)
}

fn is_cell_kind(kind: &str) -> bool {
    CELL_KINDS.iter().any(|k| kind.eq_ignore_ascii_case(k))
}

fn parse_cell(body: &[u8], url: &str) -> Option<Vec<Candidate>> {
    let mut entries = journal_entries(body, url)?;
    entries.retain(|e| e.kind.is_empty() || is_cell_kind(&e.kind));
    for e in &mut entries {
        if e.kind.is_empty() {
            e.need = Need::Kind;
        }
    }
    Some(entries)
}

/// What a piece's page says.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PageInfo {
    /// `"isAccessibleForFree"` in its JSON-LD: Some(true) only when every one says true; None
    /// when the page doesn't say
    pub free: Option<bool>,
    pub title: String,
    pub summary: String,
    pub authors: Vec<String>,
    pub published: Option<i64>,
    /// its article type (`citation_article_type`, `dc.type` or VG's title prefix), "" when it doesn't say
    pub kind: String,
}

/// Reads a piece's page: free or not, its title (the site's name taken off), writers, date,
/// summary and article type.
pub fn read_page(page_html: &str, url: &str) -> PageInfo {
    let flags: Vec<bool> = re!(r#"(?i)"isAccessibleForFree"\s*:\s*"?(true|false)"#)
        .captures_iter(page_html)
        .map(|c| c[1].eq_ignore_ascii_case("true"))
        .collect();
    let free = (!flags.is_empty()).then(|| flags.iter().all(|f| *f));
    let doc = html::parse(page_html);
    let meta = webmeta::page_meta_doc(&doc, url, "2000-01-01");
    let title =
        re!(r"\s+[-|–]\s+(Fokus|Di|Dagens industri|VG|Aftenposten|SvD|Svenska Dagbladet|Cell)$")
            .replace(meta.title.trim(), "")
            .trim()
            .to_string();
    let published = re!(r#""datePublished"\s*:\s*"([^"]+)""#)
        .captures(page_html)
        .and_then(|c| parse_date(&c[1]))
        .or_else(|| parse_date(&meta.date));
    let mut kind = doc
        .root()
        .all(|n| {
            n.name() == "meta"
                && n.attr("name").is_some_and(|x| {
                    x.eq_ignore_ascii_case("citation_article_type")
                        || x.eq_ignore_ascii_case("dc.type")
                })
        })
        .into_iter()
        .find_map(|n| n.attr("content").map(collapse).filter(|c| !c.is_empty()))
        .unwrap_or_default();
    // VG's HTML title gives the kind, its JSON-LD the headline to show.
    if kind.is_empty() && url.starts_with("https://www.vg.no/") {
        if let Some(t) = doc.root().first(|n| n.name() == "title") {
            let page_title = collapse(&t.all_text());
            kind = norwegian_title(page_title.trim_start_matches("(+) "))
                .0
                .into();
        }
    }
    PageInfo {
        free,
        title,
        summary: excerpt(&meta.abstract_text),
        authors: meta.authors,
        published,
        kind,
    }
}

// ---- a look ----

/// A list's answer to a request.
fn said(e: CoreError) -> String {
    match e {
        CoreError::Network(m) => m,
        e => e.to_string(),
    }
}

/// The site refused (HTTP 4xx), as metadata.rs words it.
fn refused(msg: &str) -> bool {
    re!(r"answered HTTP 4\d\d").is_match(msg)
}

/// What one source's look found.
#[derive(Default)]
struct Look {
    items: Vec<(Candidate, i64)>,
    /// pages opened: (their key, kept)
    checked: Vec<(String, bool)>,
    /// lists answered: (address, ETag, Last-Modified); "" for both to forget them
    validators: Vec<(String, String, String)>,
    problem: Option<String>,
    /// no list of it could be read
    failed: bool,
    /// The site refused and isn't asked again today
    refused: bool,
}

/// What a look knows before it starts: what not to offer or open again.
struct Known<'a> {
    shown: &'a HashSet<String>,
    checked: &'a BTreeMap<String, PageCheck>,
    local: &'a LocalState,
    now: i64,
}

impl Known<'_> {
    fn cutoff(&self) -> i64 {
        self.now - WINDOW_DAYS * time::DAY_MS
    }

    /// Not offered before, not looked at before, and (when the list says) recent.
    fn wanted(&self, source: Source, c: &Candidate) -> bool {
        let key = item_key(&c.doi, &c.link);
        !key.is_empty()
            && !self.shown.contains(&key)
            && !self
                .checked
                .contains_key(&source.cache_key(&webmeta::url_key(&c.link)))
            && c.published.is_none_or(|p| p >= self.cutoff())
    }

    fn validators(&self, source: Source, url: &str) -> (String, String) {
        match self.local.validators.get(&source.cache_key(url)) {
            Some(v) if v.url == url => (v.etag.clone(), v.last_modified.clone()),
            _ => (String::new(), String::new()),
        }
    }
}

enum ListAnswer {
    Same,
    New(ConditionalPage),
    Failed(String),
}

fn ask_list(
    source: Source,
    fetcher: &dyn Fetcher,
    known: &Known,
    url: &str,
    look: &mut Look,
) -> ListAnswer {
    let (etag, modified) = known.validators(source, url);
    match fetcher.fetch(url, &etag, &modified, LIST_LIMIT) {
        Ok(p) if p.not_modified => {
            look.validators
                .push((url.to_string(), p.etag.clone(), p.last_modified.clone()));
            ListAnswer::Same
        }
        Ok(p) => {
            look.validators
                .push((url.to_string(), p.etag.clone(), p.last_modified.clone()));
            ListAnswer::New(p)
        }
        Err(e) => ListAnswer::Failed(said(e)),
    }
}

/// Opens the pieces' pages that must be (at most `cap`, `pause` apart, newest first), and keeps
/// what is wanted. Pieces left for a later look (the cap) make the lists asked in full next time.
fn open_pages(
    fetcher: &SiteFetcher<'_>,
    known: &Known,
    source: Source,
    cands: Vec<Candidate>,
    cap: usize,
    pause: Duration,
    look: &mut Look,
) {
    let mut opened = 0;
    let mut left = false;
    let mut seen: HashSet<String> = HashSet::new();
    for mut c in cands {
        if !known.wanted(source, &c) || !seen.insert(item_key(&c.doi, &c.link)) {
            continue;
        }
        if c.need == Need::Nothing {
            look.items.push((c, known.now));
            continue;
        }
        if opened >= cap || look.refused {
            left = true;
            continue;
        }
        if opened > 0 {
            fetcher.pause(pause);
        }
        opened += 1;
        let page_key = source.cache_key(&webmeta::url_key(&c.link));
        let page = match fetcher.fetch(&c.link, "", "", PAGE_LIMIT) {
            Ok(p) => p,
            Err(e) => {
                let m = said(e);
                if refused(&m) {
                    if source.pauses_on_refusal() {
                        look.refused = true;
                        look.problem = Some(format!("{m}; it isn’t asked again today"));
                        left = true;
                    } else {
                        // gone or not for us: not asked again
                        look.checked.push((page_key, false));
                    }
                } else {
                    left = true;
                }
                continue;
            }
        };
        let info = read_page(&String::from_utf8_lossy(&page.body), &c.link);
        let kept = match c.need {
            // VG marks paid pieces false but omits the flag on free ones (SvD, of the same house,
            // has said which are free in its list).
            Need::Free if matches!(source, Source::Vg | Source::Svd | Source::User(_)) => {
                source.login() || info.free != Some(false)
            }
            Need::Free => info.free == Some(true),
            Need::Kind => is_cell_kind(&info.kind),
            Need::Nothing => true,
        };
        look.checked.push((page_key, kept));
        if !kept {
            continue;
        }
        if c.title.is_empty() {
            c.title = info.title;
        }
        if c.summary.is_empty() {
            c.summary = info.summary;
        }
        if c.authors.is_empty() {
            c.authors = info.authors;
        }
        if c.published.is_none() {
            c.published = info.published;
        }
        if c.kind.is_empty() {
            c.kind = info.kind;
        }
        if c.title.is_empty() || c.published.is_some_and(|p| p < known.cutoff()) {
            continue;
        }
        look.items.push((c, known.now));
    }
    if left {
        for v in look.validators.iter_mut() {
            v.1.clear();
            v.2.clear();
        }
    }
}

fn look_at(source: Source, fetcher: &SiteFetcher<'_>, known: &Known) -> Look {
    let mut look = Look::default();
    let mut problems: Vec<String> = vec![];
    let mut cands: Vec<Candidate> = vec![];
    let mut answered = 0;
    for url in source.lists() {
        if look.refused {
            break;
        }
        let p = match ask_list(source, fetcher, known, url, &mut look) {
            ListAnswer::Same => {
                answered += 1;
                continue;
            }
            ListAnswer::New(p) => p,
            ListAnswer::Failed(m) => {
                if source.pauses_on_refusal() && refused(&m) {
                    look.refused = true;
                    problems.push(format!("{m}; it isn’t asked again today"));
                } else {
                    problems.push(m);
                }
                continue;
            }
        };
        let at = if p.url.is_empty() {
            url.to_string()
        } else {
            p.url.clone()
        };
        let read: Option<Vec<Candidate>> = match source {
            Source::Guardian => parse_guardian(&p.body, &at),
            Source::Fokus => parse_fokus(&p.body),
            Source::Di if url == DI_DEBATT => Some(
                di_debatt_links(&String::from_utf8_lossy(&p.body), &at)
                    .into_iter()
                    .map(|link| Candidate {
                        link,
                        kind: "Debatt".into(),
                        need: Need::Free,
                        ..Default::default()
                    })
                    .collect(),
            ),
            Source::Di => parse_di_rss(&p.body, &at),
            Source::Nrk => parse_nrk(&p.body, &at),
            Source::Vg => Some(
                vg_meninger_links(&String::from_utf8_lossy(&p.body), &at)
                    .into_iter()
                    .map(|link| Candidate {
                        link,
                        need: Need::Free,
                        ..Default::default()
                    })
                    .collect(),
            ),
            Source::Aftenposten => parse_aftenposten(&p.body, &at),
            Source::Svd => Some(parse_svd(&String::from_utf8_lossy(&p.body), &at)),
            Source::Aftonbladet => parse_aftonbladet(&p.body, &at),
            Source::Nature => Some(parse_nature(&String::from_utf8_lossy(&p.body), &at)),
            Source::Science => parse_science(&p.body, &at),
            Source::Cell => parse_cell(&p.body, &at),
            Source::User(site) => site.candidates(&p.body, &at),
        };
        match read {
            Some(v) => {
                answered += 1;
                cands.extend(v);
            }
            None => {
                problems.push("its list couldn’t be read".into());
                // (asked in full next time)
                if let Some(v) = look.validators.iter_mut().find(|v| v.0 == url) {
                    v.1.clear();
                    v.2.clear();
                }
            }
        }
    }
    look.failed = answered == 0;
    // newest first; those without a date (Di's debate links and VG's links) after
    cands.sort_by(|a, b| {
        b.published
            .unwrap_or(i64::MIN)
            .cmp(&a.published.unwrap_or(i64::MIN))
    });
    let (cap, pause) = match source {
        Source::Di | Source::Vg | Source::Aftenposten | Source::Svd | Source::User(_) => {
            (DI_CHECKS, DI_PAUSE)
        }
        Source::Fokus => (FOKUS_CHECKS, FOKUS_PAUSE),
        _ => (CELL_CHECKS, CELL_PAUSE),
    };
    open_pages(fetcher, known, source, cands, cap, pause, &mut look);
    if let Some(p) = look.problem.take() {
        problems.push(p);
    }
    if !problems.is_empty() {
        let mut p = problems;
        p.dedup();
        look.problem = Some(format!("{}: {}.", source.name(), p.join("; ")).replace("..", "."));
    }
    look
}

fn new_item(source: Source, c: Candidate, lib: Option<&Library>, now: i64) -> OpinionItem {
    let in_library = lib
        .and_then(|l| {
            if c.doi.is_empty() {
                l.find_by_url(c.link.clone())
            } else {
                l.find_by_doi(c.doi.clone())
            }
        })
        .map(|p| p.id);
    OpinionItem {
        key: item_key(&c.doi, &c.link),
        source: source.id().into(),
        date: c.published.map(time::utc_date).unwrap_or_default(),
        published: c.published,
        title: c.title,
        link: c.link,
        authors: c.authors.into_iter().take(12).collect(),
        summary: c.summary,
        doi: c.doi,
        kind: c.kind,
        may_need_access: source.may_need_access(),
        subscription: source.login(),
        found: now / 1000 * 1000,
        in_library,
        extra: Map::new(),
    }
}

fn when(r: &OpinionItem) -> i64 {
    r.published.unwrap_or(r.found)
}

/// Puts new pieces in the list (newest first), drops what is past the window, and remembers
/// them as offered.
/// Newest first, pieces of the same moment in the sources' order, whichever answered first (and
/// none of a source that is gone).
fn sort(s: &mut OpinionState) {
    let order: HashMap<String, usize> = s
        .sources()
        .enumerate()
        .map(|(i, src)| (src.id().to_owned(), i))
        .collect();
    s.items.retain(|r| order.contains_key(&r.source));
    s.items
        .sort_by_key(|r| (std::cmp::Reverse(when(r)), order[&r.source]));
}

fn merge(s: &mut OpinionState, add: Vec<OpinionItem>, now: i64) -> u32 {
    let mut have: HashSet<String> = s.items.iter().map(|r| r.key.clone()).collect();
    let shown: HashSet<String> = s.shown.iter().cloned().collect();
    let mut found = 0;
    for r in add {
        if shown.contains(&r.key) || !have.insert(r.key.clone()) {
            continue;
        }
        s.shown.push(r.key.clone());
        if s.source(&r.source).is_some_and(|src| s.is_on(src)) {
            found += 1;
        }
        s.items.push(r);
    }
    let cutoff = now - WINDOW_DAYS * time::DAY_MS;
    s.items.retain(|r| when(r) >= cutoff);
    sort(s);
    let mut per: HashMap<String, usize> = HashMap::new();
    s.items.retain(|r| {
        let n = per.entry(r.source.clone()).or_default();
        *n += 1;
        *n <= PER_SOURCE
    });
    s.items.truncate(MAX_ITEMS);
    let excess = s.shown.len().saturating_sub(SHOWN_MAX);
    s.shown.drain(..excess);
    if s.checked.len() > CHECKED_MAX {
        let mut by_age: Vec<(i64, String)> =
            s.checked.iter().map(|(k, v)| (v.at, k.clone())).collect();
        by_age.sort();
        for (_, k) in by_age.into_iter().take(s.checked.len() - CHECKED_MAX) {
            s.checked.remove(&k);
        }
    }
    found
}

/// What a look did.
#[derive(Clone, Debug, Default, PartialEq, uniffi::Record)]
pub struct OpinionReport {
    /// false when a look was already going on, or every source is off
    pub ran: bool,
    /// new pieces
    pub found: u32,
    /// what went wrong, if anything ("Di: www.di.se answered HTTP 406; it isn’t asked again today.")
    pub problem: Option<String>,
    /// no source could be reached: the list is as it was and the look is still due
    pub failed: bool,
}

/// Looks at every source that is on (at once; each opens its pages in turn) and puts their new
/// pieces in the list.
fn run(feed: &Feed, fetcher: &dyn Transport, now: i64, tz_min: i32) -> Result<OpinionReport> {
    let files = &feed.files;
    let s = read_to_change::<OpinionState>(&path(files))?;
    let local = LocalState::read(files);
    // The login is shared with the reader's other devices, the cookies are not. Where they are
    // missing, the site is looked at as anyone sees it: its free pieces, not stubs of the paid.
    let signed_out: Vec<Site> = s
        .sites
        .iter()
        .filter(|x| x.on && x.login && !feed.signed_in(x))
        .map(|x| Site {
            login: false,
            ..x.clone()
        })
        .collect();
    let sources: Vec<Source> = s
        .sources()
        .map(|x| match x {
            Source::User(site) => {
                Source::User(signed_out.iter().find(|o| o.id == site.id).unwrap_or(site))
            }
            _ => x,
        })
        .filter(|x| {
            s.is_on(*x)
                && local
                    .paused_until
                    .get(x.id())
                    .is_none_or(|until| *until <= now)
        })
        .collect();
    if sources.is_empty() {
        if s.sources().any(|x| s.is_on(x)) {
            // every source that is on is paused for today
            return Ok(OpinionReport {
                ran: true,
                found: 0,
                problem: Some(local.problem.clone()).filter(|p| !p.is_empty()),
                failed: false,
            });
        }
        return Ok(OpinionReport::default());
    }
    let shown: HashSet<String> = s
        .shown
        .iter()
        .cloned()
        .chain(s.items.iter().map(|r| r.key.clone()))
        .collect();
    let known = Known {
        shown: &shown,
        checked: &s.checked,
        local: &local,
        now,
    };
    let known = &known;
    // Each source's pieces are saved as soon as it is done, so the list fills while the slow ones
    // (pauses between pages) go on, and a look cut short (a phone suspends the app when it is left)
    // keeps what it had. `last_run` is written at the end: until then the look is still due.
    let tomorrow = time::start_of_day(now, tz_min) + time::DAY_MS;
    let mut found = 0;
    let mut failed = true;
    let mut problems: Vec<(usize, String)> = vec![];
    // Bound the number of threads even when many sites have been added.
    for (b, batch) in sources.chunks(Source::ALL.len()).enumerate() {
        std::thread::scope(|sc| {
            let (tx, rx) = std::sync::mpsc::channel();
            for (i, src) in batch.iter().copied().enumerate() {
                let tx = tx.clone();
                sc.spawn(move || {
                    let look = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        look_at(src, &SiteFetcher::new(fetcher, feed, src), known)
                    }))
                    .unwrap_or_else(|_| Look {
                        failed: true,
                        problem: Some(format!("{}: the look failed.", src.name())),
                        ..Default::default()
                    });
                    let _ = tx.send((b * Source::ALL.len() + i, src, look));
                });
            }
            drop(tx);
            for (i, src, mut look) in rx {
                failed &= look.failed;
                let problem = look.problem.take();
                let away = signed_out.iter().any(|o| o.id == src.id());
                let (n, kept) = save_look(feed, src, away, look, now, tomorrow)?;
                found += n;
                if let Some(p) = problem.filter(|_| kept) {
                    problems.push((i, p));
                }
            }
            Ok::<(), CoreError>(())
        })?;
    }
    problems.sort();
    let problems: Vec<String> = problems.into_iter().map(|(_, p)| p).collect();
    let mut problem = problems.join(" ");
    if failed {
        problem = format!("Couldn’t reach the opinion pages. {problem}")
            .trim()
            .to_string();
    }
    let _guard = feed.lock.lock().unwrap();
    if !failed {
        change(files, |h| h.last_run = Some(now / 1000 * 1000))?;
    }
    let mut local = LocalState::read(files);
    local.problem = problem.clone();
    local.save(files)?;
    Ok(OpinionReport {
        ran: true,
        found,
        problem: (!problem.is_empty()).then_some(problem),
        failed,
    })
}

/// Saves what one source's look found: how many new pieces, and whether the look still counted
/// (not if the source was removed, turned off or changed its access meanwhile). `away`: signed in
/// on another device only, so looked at without the login.
fn save_look(
    feed: &Feed,
    src: Source,
    away: bool,
    look: Look,
    now: i64,
    tomorrow: i64,
) -> Result<(u32, bool)> {
    let files = &feed.files;
    // Never hold the write lock across requests or callbacks.
    let _guard = feed.lock.lock().unwrap();
    let current: OpinionState = read_to_change(&path(files))?;
    if current.source(src.id()).is_none() {
        return Ok((0, false));
    }
    let mut local = LocalState::read(files);
    local.paused_until.retain(|_, until| *until > now);
    if look.refused {
        local.paused_until.insert(src.id().into(), tomorrow);
    }
    let same = match (current.source(src.id()), src) {
        (Some(Source::User(c)), Source::User(x)) if away => {
            c.login && c.list_url == x.list_url && c.on
        }
        (c, _) => c == Some(src) && current.is_on(src),
    };
    if !same {
        local.save(files)?;
        return Ok((0, false));
    }
    for (url, etag, modified) in look.validators {
        let key = src.cache_key(&url);
        if etag.is_empty() && modified.is_empty() {
            local.validators.remove(&key);
        } else {
            local.validators.insert(
                key,
                FeedValidators {
                    url,
                    etag,
                    last_modified: modified,
                },
            );
        }
    }
    let mut found = 0;
    if !look.items.is_empty() || !look.checked.is_empty() {
        let items: Vec<OpinionItem> = look
            .items
            .into_iter()
            .map(|(c, at)| new_item(src, c, Some(&feed.lib), at))
            .collect();
        found = change(files, |h| {
            for (k, kept) in look.checked {
                h.checked.insert(
                    k,
                    PageCheck {
                        kept,
                        at: now / 1000 * 1000,
                    },
                );
            }
            merge(h, items, now)
        })?;
    }
    // after the pieces: a list is only "seen" once what it gave is saved
    local.save(files)?;
    Ok((found, true))
}

/// Whether a look is due: once a day at the morning time, on whichever device is opened first. Not
/// before the list's first look, which opening it starts.
pub fn is_due(files: &Files, now: i64, tz_min: i32) -> bool {
    let s = read(files);
    if !s.sources().any(|x| s.is_on(x)) {
        return false;
    }
    let Some(last) = s.last_run else { return false };
    last < ForYouState::default().last_morning(now, tz_min)
}

// ---- feedback ----

/// Not for Me: off the list (and never offered again). The piece taken off, to undo it with.
pub fn dismiss(files: &Files, key: &str) -> Result<Option<OpinionItem>> {
    change(files, |s| {
        let at = s.items.iter().position(|r| r.key == key)?;
        Some(s.items.remove(at))
    })
}

/// Undo of Not for Me: the piece back at its place in the list.
fn undismiss(files: &Files, item: OpinionItem) -> Result<()> {
    change(files, |s| {
        if !s.items.iter().any(|r| r.key == item.key) {
            s.items.push(item);
            sort(s);
        }
    })
}

/// A source on or off. Off, its pieces are kept but not shown, and it isn't asked; on again, its
/// lists are asked in full at the next look.
pub fn set_source(files: &Files, id: &str, on: bool) -> Result<()> {
    let state = read(files);
    let Some(src) = state.source(id) else {
        return Err(CoreError::Invalid(format!("No opinion source “{id}”.")));
    };
    if on {
        let mut local = LocalState::read(files);
        for url in src.lists() {
            local.validators.remove(&src.cache_key(url));
        }
        local.save(files)?;
    }
    change(files, |s| {
        if let Some(site) = s.sites.iter_mut().find(|site| site.id == id) {
            site.on = on;
        } else {
            s.off.retain(|x| x != id);
            if !on {
                s.off.push(id.into());
            }
        }
    })
}

/// The app has already added the piece. Only tag it and remember its library ID.
fn filed(lib: &Library, files: &Files, key: &str, id: &str) -> Result<()> {
    let state = read(files);
    let item = state
        .items
        .iter()
        .find(|r| r.key == key)
        .ok_or_else(|| CoreError::NotFound(key.into()))?;
    if let Some(src) = state.source(&item.source) {
        lib.set_tag(id.to_string(), src.name().into(), true)?;
    }
    change(files, |s| {
        if let Some(r) = s.items.iter_mut().find(|r| r.key == key) {
            r.in_library = Some(id.to_string());
        }
    })
}

// ---- what the apps show ----

/// A source, as the settings list it.
#[derive(Serialize, Clone, Debug, PartialEq, uniffi::Record)]
pub struct OpinionSourceView {
    /// Built-in slug or the UUID of an added site.
    pub id: String,
    /// "The Guardian"
    pub name: String,
    /// "Free debate pieces and editorials only"
    pub about: String,
    pub on: bool,
}

/// A piece in the list.
#[derive(Serialize, Clone, Debug, PartialEq, uniffi::Record)]
pub struct OpinionItemView {
    pub key: String,
    pub title: String,
    /// the source's name ("The Guardian") and id ("guardian")
    pub source: String,
    pub source_id: String,
    /// the piece's address (Open in Browser; read as a web page when it has no DOI)
    pub link: String,
    /// its local date, "2026-12-29" ("" when unknown)
    pub date: String,
    /// "29 Dec (yesterday)"
    pub when: Option<String>,
    pub authors: Vec<String>,
    /// "Polly Toynbee · Opinion": the writers and the kind of piece
    pub byline: String,
    pub kind: String,
    /// its first lines, about 300 characters
    pub summary: String,
    /// a DOI: the piece is a paper (added by its DOI, so your institution's access works)
    pub doi: String,
    /// a subscription or your institution's access may be needed to read it (Science, Cell)
    pub may_need_access: bool,
    /// From a site the reader has signed in to.
    pub subscription: bool,
    pub in_library: Option<String>,
}

/// The Opinion list.
#[derive(Serialize, Clone, Debug, PartialEq, uniffi::Record)]
pub struct OpinionView {
    pub sources: Vec<OpinionSourceView>,
    /// newest first (the sources turned on)
    pub items: Vec<OpinionItemView>,
    /// "The Guardian, Fokus, Di and 6 more · last 10 days"
    pub subtitle: String,
    /// None before the list's first look (opening it starts one)
    pub last_run: Option<i64>,
    /// what went wrong in this device's latest look (orange, with Retry)
    pub problem: Option<String>,
}

fn who(authors: &[String]) -> String {
    match authors.first() {
        Some(a) if authors.len() > 2 => format!("{a} et al."),
        Some(a) if authors.len() == 2 => format!("{a} and {}", authors[1]),
        Some(a) => a.clone(),
        None => String::new(),
    }
}

fn item_view(s: &OpinionState, r: &OpinionItem, now: i64, tz_min: i32) -> OpinionItemView {
    let local_date = match r.published {
        Some(p) => {
            let (y, m, d) = time::civil(time::local_day(p, tz_min));
            format!("{y:04}-{m:02}-{d:02}")
        }
        None => r.date.clone(),
    };
    let src = s.source(&r.source);
    OpinionItemView {
        key: r.key.clone(),
        title: r.title.clone(),
        source: src
            .map(|s| s.name().to_string())
            .unwrap_or_else(|| r.source.clone()),
        source_id: r.source.clone(),
        link: if feeds::is_web_link(&r.link) {
            r.link.clone()
        } else {
            String::new()
        },
        when: if local_date.is_empty() {
            None
        } else {
            time::published_label(&local_date, now, tz_min)
                .map(|l| l.trim_start_matches("Published ").to_string())
        },
        date: local_date,
        authors: r.authors.clone(),
        byline: [who(&r.authors), r.kind.clone()]
            .into_iter()
            .filter(|x| !x.is_empty())
            .collect::<Vec<_>>()
            .join(" · "),
        kind: r.kind.clone(),
        summary: r.summary.clone(),
        doi: r.doi.clone(),
        may_need_access: r.may_need_access,
        subscription: r.subscription,
        in_library: r.in_library.clone(),
    }
}

pub fn view(s: &OpinionState, local_problem: Option<&str>, now: i64, tz_min: i32) -> OpinionView {
    let on: Vec<Source> = s.sources().filter(|x| s.is_on(*x)).collect();
    let names: Vec<String> = on.iter().map(|x| x.name().to_string()).collect();
    let names = match names.len() {
        0 => String::new(),
        1 => names[0].clone(),
        n @ 2..=4 => format!("{} and {}", names[..n - 1].join(", "), names[n - 1]),
        n => format!("{} and {} more", names[..3].join(", "), n - 3),
    };
    let cutoff = now - WINDOW_DAYS * time::DAY_MS;
    OpinionView {
        sources: s
            .sources()
            .map(|x| OpinionSourceView {
                id: x.id().into(),
                name: x.name().into(),
                about: x.about().into(),
                on: s.is_on(x),
            })
            .collect(),
        items: s
            .items
            .iter()
            .filter(|r| s.source(&r.source).is_some_and(|x| s.is_on(x)) && when(r) >= cutoff)
            .map(|r| item_view(s, r, now, tz_min))
            .collect(),
        subtitle: [
            names,
            if on.is_empty() {
                String::new()
            } else {
                format!("last {WINDOW_DAYS} days")
            },
        ]
        .into_iter()
        .filter(|x| !x.is_empty())
        .collect::<Vec<_>>()
        .join(" · "),
        last_run: s.last_run,
        problem: local_problem.filter(|p| !p.is_empty()).map(str::to_string),
    }
}

// ---- the handle ----

/// One feed per open Ting library. Blocking work should run off the main thread.
#[derive(uniffi::Object)]
pub struct Feed {
    lib: Arc<Library>,
    files: Files,
    lock: Mutex<()>,
    running: AtomicBool,
    cookies: Mutex<Option<Arc<dyn CookieSource>>>,
    /// Pieces dismissed since the app started, for Undo.
    dismissed: Mutex<Vec<OpinionItem>>,
}

impl Feed {
    fn state(&self) -> OpinionState {
        read(&self.files)
    }

    // A long look may span a logout or removal. Check the current setting
    // before each authenticated request and never call Swift under a lock.
    pub(crate) fn site_cookie(&self, site: &Site, host: &str) -> Result<Option<String>> {
        let provider = self.cookies.lock().unwrap().clone();
        let Some(provider) = provider else {
            return Ok(None);
        };
        if !self.state().sites.contains(site) {
            return Err(CoreError::Invalid(
                "Site settings changed during refresh".into(),
            ));
        }
        Ok(provider.cookie_header(host.into()))
    }

    /// Whether this device holds cookies for a site (its login may come from another device).
    fn signed_in(&self, site: &Site) -> bool {
        let provider = self.cookies.lock().unwrap().clone();
        let host = url::Url::parse(&site.url)
            .ok()
            .and_then(|u| u.host_str().map(str::to_owned));
        match (provider, host) {
            (Some(p), Some(h)) => p.cookie_header(h).is_some_and(|c| !c.is_empty()),
            _ => false,
        }
    }

    /// Looks with this fetcher (the tests' recorded answers).
    fn run_with(&self, fetcher: &dyn Transport, now_ms: i64, tz_min: i32) -> Result<OpinionReport> {
        if self.running.swap(true, Ordering::SeqCst) {
            return Ok(OpinionReport::default());
        }
        let r = run(self, fetcher, now_ms, tz_min);
        self.running.store(false, Ordering::SeqCst);
        r
    }
}

#[uniffi::export]
impl Feed {
    /// Use the same library folder as Library.open and a device-local app folder.
    #[uniffi::constructor]
    pub fn new(library: Arc<Library>, library_dir: String, local_dir: String) -> Arc<Self> {
        Arc::new(Feed {
            lib: library,
            files: Files::new(library_dir, local_dir),
            lock: Mutex::new(()),
            running: AtomicBool::new(false),
            dismissed: Mutex::new(Vec::new()),
            cookies: Mutex::new(None),
        })
    }

    pub fn view(&self, now_ms: i64, tz_min: i32) -> OpinionView {
        let local = LocalState::read(&self.files);
        view(&self.state(), Some(local.problem.as_str()), now_ms, tz_min)
    }

    /// One piece as the list shows it.
    pub fn item(&self, key: String, now_ms: i64, tz_min: i32) -> Option<OpinionItemView> {
        let s = self.state();
        s.items
            .iter()
            .find(|r| r.key == key)
            .map(|r| item_view(&s, r, now_ms, tz_min))
    }

    /// A source on or off, by its id in the view's sources.
    pub fn set_source(&self, id: String, on: bool) -> Result<()> {
        let _g = self.lock.lock().unwrap();
        set_source(&self.files, &id, on)
    }

    /// Whether the day's look, from 07:00 local time, is still to be made.
    pub fn is_due(&self, now_ms: i64, tz_min: i32) -> bool {
        is_due(&self.files, now_ms, tz_min)
    }

    /// Refresh now. Added sites, Di, VG and Aftenposten check pages three seconds apart.
    pub fn run(&self, now_ms: i64, tz_min: i32) -> Result<OpinionReport> {
        self.run_with(&NetFetcher, now_ms, tz_min)
    }

    /// Not for Me: off the list for good, unless undone.
    pub fn dismiss(&self, key: String) -> Result<()> {
        let _g = self.lock.lock().unwrap();
        if let Some(item) = dismiss(&self.files, &key)? {
            self.dismissed.lock().unwrap().push(item);
        }
        Ok(())
    }

    /// Puts back a piece dismissed since the app started. Nothing happens for another.
    pub fn undo_dismiss(&self, key: String) -> Result<()> {
        let _g = self.lock.lock().unwrap();
        let mut dismissed = self.dismissed.lock().unwrap();
        if let Some(at) = dismissed.iter().position(|r| r.key == key) {
            undismiss(&self.files, dismissed[at].clone())?;
            dismissed.remove(at);
        }
        Ok(())
    }

    /// Tag the newly added library item with its source.
    pub fn filed(&self, key: String, id: String) -> Result<()> {
        let _g = self.lock.lock().unwrap();
        filed(&self.lib, &self.files, &key, &id)
    }

    /// A piece with a DOI (Nature, Science, Cell) as a paper's details, to add it by its DOI (the
    /// lookup falls back on them). None for one without: add its link as a web page.
    pub fn item_meta(&self, key: String) -> Option<PaperMeta> {
        let s = self.state();
        s.items
            .iter()
            .find(|r| r.key == key && !r.doi.is_empty())
            .cloned()
            .map(|r| PaperMeta {
                journal: s
                    .source(&r.source)
                    .map(|s| s.name().to_string())
                    .unwrap_or_default(),
                title: r.title,
                authors: r.authors,
                date: r.date,
                doi: r.doi,
                url: r.link,
                abstract_text: r.summary,
                ..Default::default()
            })
    }
}

#[cfg(test)]
mod tests;
