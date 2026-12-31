//! The lists read from fixtures (testdata/opinion: saved from the sites on 30 Dec 2026 and
//! trimmed; Di's and one Cell page hand-written, see their comments), and looks on recorded
//! answers (no network).

use super::*;

const GUARDIAN: &str = include_str!("../testdata/opinion/guardian.xml");
const FOKUS: &str = include_str!("../testdata/opinion/fokus-posts.json");
const FOKUS_PAID: &str = include_str!("../testdata/opinion/fokus-article-paid.html");
const FOKUS_FREE: &str = include_str!("../testdata/opinion/fokus-article-free.html");
const DI_RSS_XML: &str = include_str!("../testdata/opinion/di-rss.xml");
const DI_PAGE: &str = include_str!("../testdata/opinion/di-debatt.html");
const DI_FREE: &str = include_str!("../testdata/opinion/di-article-free.html");
const NRK: &str = include_str!("../testdata/opinion/nrk-ytring.rss");
const VG_PAGE: &str = include_str!("../testdata/opinion/vg-meninger.html");
const VG_FREE: &str = include_str!("../testdata/opinion/vg-free.html");
const VG_PAID: &str = include_str!("../testdata/opinion/vg-paid.html");
const AFTENPOSTEN: &str = include_str!("../testdata/opinion/aftenposten-meninger.rss");
const AFTENPOSTEN_PAID: &str = include_str!("../testdata/opinion/aftenposten-paid.html");
const NATURE: &str = include_str!("../testdata/opinion/nature-comment.html");
const SCIENCE: &str = include_str!("../testdata/opinion/science.xml");
const CELL: &str = include_str!("../testdata/opinion/cell.xml");
const CELL_PAGE: &str = include_str!("../testdata/opinion/cell-article.html");

const FOKUS_FREE_URL: &str =
    "https://www.fokus.se/sticket/barnens-rattigheter-ska-ocksa-galla-hemma/";
const FOKUS_PAID_URL: &str =
    "https://www.fokus.se/kronika/stockholms-tyckonomer-borde-besoka-sverige/";
const DI_FREE_URL: &str =
    "https://www.di.se/debatt/framtiden-ar-inte-en-prognos-den-ar-ett-resultat/";
const DI_LEDARE_URL: &str = "https://www.di.se/ledare/sverige-kan-bli-europas-silicon-valley/";
const VG_FIRST_URL: &str = "https://www.vg.no/nyheter/i/kM3nO6/vm-feberen-og-ki-hva-vet-claude-om-livets-stoerste-oeyeblikk";
const VG_FREE_URL: &str = "https://www.vg.no/nyheter/i/6PzOvz/navi-pillay-er-en-ekte-helt";
const VG_PAID_URL: &str = "https://www.vg.no/nyheter/i/BrlLBg/selvsagt-skal-vi-vaere-stolte";
const AFTENPOSTEN_PAID_URL: &str = "https://www.aftenposten.no/meninger/kommentar/i/Lo1rb4/fasaden-sprakk-til-slutt-nrk-er-vinneren";
const AFTENPOSTEN_LEDER_URL: &str =
    "https://www.aftenposten.no/meninger/leder/i/53nlp6/alvorlig-svikt-fra-justisdepartementet";
const CELL_PAGE_URL: &str = "https://www.cell.com/cell/fulltext/S0092-8674(26)01499-1";

/// A Di piece behind the paywall, as its JSON-LD says.
const DI_PAID: &str = r#"<html><head><meta property="og:title" content="En betald text | Di"><script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":false,"datePublished":"2026-12-28T05:00:00Z"}</script></head><body></body></html>"#;
/// Di's editorial, free.
const DI_LEDARE_FREE: &str = r#"<html><head><meta property="og:title" content="Sverige kan bli Europas Silicon Valley"><script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":true,"datePublished":"2026-12-30T05:17:34Z","author":{"@type":"Person","name":"Di Ledare"}}</script></head><body></body></html>"#;

/// 2026-12-24T12:00:00Z
fn now() -> i64 {
    at("2026-12-24T12:00:00Z")
}
const CET: i32 = 60;

fn at(iso: &str) -> i64 {
    time::parse_iso8601(iso).unwrap()
}

/// Recorded answers by address, with an ETag each (a 304 when it is given back); a status for an
/// address that refuses. Unrecorded Di, VG and Aftenposten pieces are paid.
struct Net {
    pages: Mutex<HashMap<String, (String, String)>>,
    status: Mutex<HashMap<String, u16>>,
    calls: Mutex<Vec<String>>,
    signed: Mutex<Vec<(String, String)>>,
    pauses: Mutex<Vec<Duration>>,
}

const EMPTY_FEED: &str = r#"<rss version="2.0"><channel><title>Empty</title></channel></rss>"#;

impl Net {
    fn new() -> Net {
        let mut pages = HashMap::new();
        for (u, body) in [
            (GUARDIAN_FEED, GUARDIAN),
            (FOKUS_POSTS, FOKUS),
            (FOKUS_FREE_URL, FOKUS_FREE),
            (FOKUS_PAID_URL, FOKUS_PAID),
            (DI_DEBATT, DI_PAGE),
            (DI_RSS, DI_RSS_XML),
            (DI_FREE_URL, DI_FREE),
            (DI_LEDARE_URL, DI_LEDARE_FREE),
            (NRK_FEED, NRK),
            (VG_MENINGER, VG_PAGE),
            (VG_FREE_URL, VG_FREE),
            (VG_PAID_URL, VG_PAID),
            (AFTENPOSTEN_FEED, AFTENPOSTEN),
            (AFTENPOSTEN_PAID_URL, AFTENPOSTEN_PAID),
            // A free editorial for the test (the saved Aftenposten page is paid).
            (
                AFTENPOSTEN_LEDER_URL,
                r#"<script type="application/ld+json">{"@type":"NewsArticle","isAccessibleForFree":true}</script>"#,
            ),
            // (their own test has pieces for them)
            (SVD_LISTS[0], "<html><body></body></html>"),
            (SVD_LISTS[1], "<html><body></body></html>"),
            (AFTONBLADET_FEEDS[0], EMPTY_FEED),
            (AFTONBLADET_FEEDS[1], EMPTY_FEED),
            (NATURE_LISTS[0], NATURE),
            (
                NATURE_LISTS[1],
                "<html><body><p>No articles.</p></body></html>",
            ),
            (
                NATURE_LISTS[2],
                "<html><body><p>No articles.</p></body></html>",
            ),
            (SCIENCE_FEED, SCIENCE),
            (CELL_FEED, CELL),
            (CELL_PAGE_URL, CELL_PAGE),
        ] {
            pages.insert(
                u.to_string(),
                (body.to_string(), format!("\"{}-v1\"", u.len())),
            );
        }
        Net {
            pages: Mutex::new(pages),
            status: Mutex::new(HashMap::new()),
            calls: Mutex::new(vec![]),
            signed: Mutex::new(vec![]),
            pauses: Mutex::new(vec![]),
        }
    }

    fn set(&self, url: &str, body: &str, etag: &str) {
        self.pages
            .lock()
            .unwrap()
            .insert(url.into(), (body.into(), etag.into()));
    }

    fn refuse(&self, url: &str, code: u16) {
        self.status.lock().unwrap().insert(url.into(), code);
    }

    fn calls(&self, url: &str) -> usize {
        self.calls
            .lock()
            .unwrap()
            .iter()
            .filter(|c| *c == url)
            .count()
    }

    fn calls_to(&self, host: &str) -> usize {
        self.calls
            .lock()
            .unwrap()
            .iter()
            .filter(|c| c.contains(host))
            .count()
    }

    fn clear(&self) {
        self.calls.lock().unwrap().clear();
    }
}

fn host(url: &str) -> String {
    url.split('/').nth(2).unwrap_or("").to_string()
}

impl Fetcher for Net {
    fn fetch(
        &self,
        url: &str,
        etag: &str,
        _last_modified: &str,
        _limit: Duration,
    ) -> Result<ConditionalPage> {
        self.calls.lock().unwrap().push(url.to_string());
        if let Some(code) = self.status.lock().unwrap().get(url) {
            return Err(CoreError::Network(format!(
                "{} answered HTTP {code}",
                host(url)
            )));
        }
        let known = self.pages.lock().unwrap().get(url).cloned();
        let known = known.or_else(|| {
            url.starts_with("https://www.di.se/debatt/")
                .then(|| (DI_PAID.to_string(), String::new()))
        });
        let known = known.or_else(|| {
            url.starts_with("https://www.vg.no/nyheter/i/")
                .then(|| (VG_PAID.to_string(), String::new()))
        });
        let known = known.or_else(|| {
            url.starts_with("https://www.aftenposten.no/meninger/")
                .then(|| (AFTENPOSTEN_PAID.to_string(), String::new()))
        });
        match known {
            Some((_, tag)) if !etag.is_empty() && etag == tag => Ok(ConditionalPage {
                url: url.into(),
                not_modified: true,
                etag: tag,
                ..Default::default()
            }),
            Some((body, tag)) => Ok(ConditionalPage {
                url: url.into(),
                body: body.into_bytes(),
                etag: tag,
                content_type: "text/html".into(),
                ..Default::default()
            }),
            None => Err(CoreError::Network(format!(
                "{} answered HTTP 404",
                host(url)
            ))),
        }
    }
}

impl Transport for Net {
    fn pause(&self, duration: Duration) {
        self.pauses.lock().unwrap().push(duration);
    }

    fn fetch_signed(
        &self,
        url: &url::Url,
        cookie: &str,
        etag: &str,
        modified: &str,
        limit: Duration,
    ) -> Result<ConditionalPage> {
        self.signed
            .lock()
            .unwrap()
            .push((url.to_string(), cookie.into()));
        self.fetch(url.as_str(), etag, modified, limit)
    }
}

struct TestFeed {
    feed: Arc<Feed>,
    _dir: tempfile::TempDir,
}

impl std::ops::Deref for TestFeed {
    type Target = Feed;
    fn deref(&self) -> &Feed {
        &self.feed
    }
}

fn setup() -> (TestFeed, Arc<Library>, Files) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("library");
    let cache = dir.path().join("cache");
    let lib = Library::open(
        root.to_string_lossy().into(),
        cache.to_string_lossy().into(),
        "test".into(),
    )
    .unwrap();
    let local = dir.path().join("local");
    let h = Feed::new(
        lib.clone(),
        root.to_string_lossy().into(),
        local.to_string_lossy().into(),
    );
    (
        TestFeed { feed: h, _dir: dir },
        lib,
        Files::new(&root, &local),
    )
}

fn of(v: &OpinionView, source: &str) -> Vec<OpinionItemView> {
    v.items
        .iter()
        .filter(|i| i.source_id == source)
        .cloned()
        .collect()
}

// ---- the parsers ----

#[test]
fn reads_the_guardian() {
    let c = parse_guardian(GUARDIAN.as_bytes(), GUARDIAN_FEED).unwrap();
    let links: Vec<&str> = c.iter().map(|x| x.link.as_str()).collect();
    // the video and the cartoon are left out; the newsletter's sign-up page is past the window later
    assert!(
        !links
            .iter()
            .any(|l| l.contains("/video/") || l.contains("/picture/")),
        "{links:?}"
    );
    assert_eq!(c.len(), 5);
    let first = &c[0];
    // the writer off the title, as the author
    assert_eq!(first.title, "The best year: In 1176BCE, the ‘downfall of civilisation’ gave many their first taste of freedom");
    assert_eq!(first.authors, ["Josephine Quinn"]);
    assert_eq!(first.published, Some(at("2026-12-30T06:00:14Z")));
    assert!(
        first
            .summary
            .starts_with("It spelled disaster for the rich and powerful"),
        "{}",
        first.summary
    );
    assert!(!first.summary.contains('<'));
    assert_eq!(first.need, Need::Nothing);
    assert!(c
        .iter()
        .any(|x| x.title.starts_with("As I turn 80") && x.authors == ["Polly Toynbee"]));
}

#[test]
fn reads_fokus_posts() {
    let c = parse_fokus(FOKUS.as_bytes()).unwrap();
    assert_eq!(c.len(), 6);
    assert_eq!(
        c[0].title,
        "Lars Ohly har inte glömt hur man kramar en diktatur"
    );
    assert_eq!(c[0].kind, "Sticket");
    assert_eq!(c[2].kind, "Krönika");
    // `date` alone is Stockholm's time
    assert_eq!(c[0].published, Some(at("2026-12-29T22:49:34Z")));
    assert!(c[0].summary.starts_with("I den svenska offentligheten"));
    assert!(c.iter().all(|x| x.need == Need::Free));
    // date_gmt when it is there
    let one = br#"[{"date":"2026-07-01T10:00:00","date_gmt":"2026-07-01T08:00:00","link":"https://www.fokus.se/debatt/x-y-z/","title":{"rendered":"A &amp; B"},"excerpt":{"rendered":"<p>Hi</p>"}}]"#;
    let c = parse_fokus(one).unwrap();
    assert_eq!(c[0].published, Some(at("2026-07-01T08:00:00Z")));
    assert_eq!(c[0].title, "A & B");
    assert_eq!(parse_fokus(b"<html>not json</html>"), None);
}

#[test]
fn reads_whether_a_page_is_free() {
    let paid = read_page(FOKUS_PAID, FOKUS_PAID_URL);
    assert_eq!(paid.free, Some(false));
    let free = read_page(FOKUS_FREE, FOKUS_FREE_URL);
    assert_eq!(free.free, Some(true));
    // the site's name off the title, the writer and the date from the page
    assert_eq!(free.title, "Stockholms tyckonomer borde besöka Sverige");
    assert_eq!(free.authors, ["Sofie Löwenmark"]);
    assert_eq!(free.published, Some(at("2026-12-29T08:58:55Z")));
    let di = read_page(DI_FREE, DI_FREE_URL);
    assert_eq!(di.free, Some(true));
    assert_eq!(
        di.title,
        "”Framtiden är inte en prognos – den är ett resultat”"
    );
    assert_eq!(di.authors, ["Anna Andersson", "Erik Berg"]);
    assert_eq!(di.published, Some(at("2026-12-29T05:00:00Z")));
    assert!(di.summary.starts_with("Sverige behöver sluta vänta"));
    // a page that doesn't say isn't taken as free; one free part and one paid is paid
    assert_eq!(
        read_page(
            "<html><head><title>x</title></head></html>",
            "https://x.org"
        )
        .free,
        None
    );
    assert_eq!(
        read_page(
            r#"{"isAccessibleForFree":true} {"isAccessibleForFree":"False"}"#,
            "https://x.org"
        )
        .free,
        Some(false)
    );
    // Cell's article type
    assert_eq!(read_page(CELL_PAGE, CELL_PAGE_URL).kind, "Commentary");
}

#[test]
fn reads_di() {
    let links = di_debatt_links(DI_PAGE, DI_DEBATT);
    // each piece once; the section's own pages aren't pieces
    assert_eq!(
        links,
        [
            DI_FREE_URL,
            "https://www.di.se/debatt/slopa-skatten-pa-sparande-i-isk/",
            "https://www.di.se/debatt/replik-isk-ar-redan-gynnsamt/"
        ]
    );
    let led = parse_di_rss(DI_RSS_XML.as_bytes(), DI_RSS).unwrap();
    assert_eq!(led.len(), 1);
    assert_eq!(led[0].link, DI_LEDARE_URL);
    assert_eq!(led[0].title, "Sverige kan bli Europas Silicon Valley");
    assert_eq!(led[0].kind, "Ledare");
    assert_eq!(led[0].need, Need::Free);
}

#[test]
fn reads_nrk_ytring() {
    let c = parse_nrk(NRK.as_bytes(), NRK_FEED).unwrap();
    assert_eq!(c.len(), 20);
    assert!(c
        .iter()
        .all(|x| x.title != "NRK logo" && x.need == Need::Nothing));
    assert_eq!(c[0].title, "Cubakrisen");
    assert_eq!(c[0].kind, "Kronikk");
    assert_eq!(c[0].link, "https://www.nrk.no/artikkel/cubakrisen-1537249");
    assert_eq!(c[0].authors, ["Benedicte Bull"]);
    assert_eq!(c[0].published, Some(at("2026-12-30T16:51:14Z")));
    assert_eq!(c[3].kind, "Kommentar");
    assert_eq!(c[3].title, "Fiffen og folket i fjæra");
    assert_eq!(c[7].kind, "Korrespondentbrev");
    let more = br#"<rss><channel><item><title>Debatt: A: B</title><link>/a</link></item><item><title>Oslo: C</title><link>/c</link></item></channel></rss>"#;
    let c = parse_nrk(more, NRK_FEED).unwrap();
    assert_eq!(c[0].kind, "Debatt");
    assert_eq!(c[0].title, "A: B");
    assert_eq!(c[1].kind, "");
    assert_eq!(c[1].title, "Oslo: C");
}

#[test]
fn reads_vg() {
    assert_eq!(
        vg_meninger_links(VG_PAGE, VG_MENINGER),
        [VG_FIRST_URL, VG_FREE_URL, VG_PAID_URL]
    );
    let links = r#"<a href="/nyheter/i/a1/test">one</a><a href="https://www.vg.no/nyheter/i/a1/test">again</a><a href="https://example.org/nyheter/i/b2/test">elsewhere</a>"#;
    assert_eq!(
        vg_meninger_links(links, VG_MENINGER),
        ["https://www.vg.no/nyheter/i/a1/test"]
    );
    let free = read_page(VG_FREE, VG_FREE_URL);
    assert_eq!(free.free, None);
    assert_eq!(free.title, "For en dame!");
    assert_eq!(free.kind, "Kommentar");
    assert_eq!(free.authors, ["Ayesha Wolasmal"]);
    assert_eq!(free.published, Some(at("2026-12-10T17:37:32Z")));
    let paid = read_page(VG_PAID, VG_PAID_URL);
    assert_eq!(paid.free, Some(false));
    assert_eq!(paid.title, "Selvsagt skal vi være stolte");
    assert_eq!(paid.kind, "Leder");
}

#[test]
fn reads_aftenposten() {
    let c = parse_aftenposten(AFTENPOSTEN.as_bytes(), AFTENPOSTEN_FEED).unwrap();
    assert_eq!(c.len(), 42);
    assert!(c.iter().all(|x| x.need == Need::Free));
    assert_eq!(c[0].title, "Fasaden sprakk til slutt. NRK er vinneren.");
    assert_eq!(c[0].link, AFTENPOSTEN_PAID_URL);
    assert_eq!(c[0].published, Some(at("2026-12-30T16:58:23Z")));
    assert_eq!(c[0].kind, "Kommentar");
    assert_eq!(c[1].kind, "Leder");
    assert_eq!(c[4].kind, "Kronikk");
    assert_eq!(c[5].kind, "Debatt");
    let paid = read_page(AFTENPOSTEN_PAID, AFTENPOSTEN_PAID_URL);
    assert_eq!(paid.free, Some(false));
    assert_eq!(paid.title, "Han hamret løs. NRK er vinneren.");
}

#[test]
fn reads_nature() {
    let c = parse_nature(NATURE, NATURE_LISTS[0]);
    assert_eq!(c.len(), 4);
    let first = &c[0];
    assert_eq!(
        first.title,
        "How the oil crisis is reshaping the electric-vehicle transition"
    );
    assert_eq!(
        first.link,
        "https://www.nature.com/articles/d41586-026-04032-9"
    );
    assert_eq!(first.doi, "10.1038/d41586-026-04032-9");
    assert_eq!(first.kind, "Comment");
    assert_eq!(first.published, Some(at("2026-12-16T00:00:00Z")));
    assert_eq!(
        first.authors,
        ["Hengrui Liu", "Gang He", "Elizabeth J. Wilson"]
    );
    assert!(first
        .summary
        .starts_with("Technology has made rapid electrification possible"));
    assert!(parse_nature("<html><body>No articles.</body></html>", NATURE_LISTS[1]).is_empty());
}

#[test]
fn reads_science() {
    let c = parse_science(SCIENCE.as_bytes(), SCIENCE_FEED).unwrap();
    let kinds: Vec<&str> = c.iter().map(|x| x.kind.as_str()).collect();
    // research, books and news are left out
    assert_eq!(kinds.len(), 4);
    for k in SCIENCE_KINDS {
        assert!(kinds.contains(&k), "{kinds:?}");
    }
    let ed = c.iter().find(|x| x.kind == "Editorial").unwrap();
    assert_eq!(ed.title, "More AI requires more mathematicians");
    assert_eq!(ed.doi, "10.1126/science.aen5026");
    assert_eq!(
        ed.link,
        "https://www.science.org/doi/10.1126/science.aen5026"
    );
    // the description is only the issue's page numbers
    assert_eq!(ed.summary, "");
}

#[test]
fn reads_cell() {
    let c = parse_cell(CELL.as_bytes(), CELL_FEED).unwrap();
    // the two Previews, and the one the feed gives no kind for (its page is asked)
    assert_eq!(c.len(), 3);
    assert_eq!(c.iter().filter(|x| x.kind == "Preview").count(), 2);
    let p = &c.iter().find(|x| x.kind == "Preview").unwrap();
    assert_eq!(
        p.link,
        "https://www.cell.com/cell/fulltext/S0092-8674(26)01456-X"
    );
    assert_eq!(p.doi, "10.1016/j.cell.2026.11.042");
    let unknown = c.iter().find(|x| x.kind.is_empty()).unwrap();
    assert_eq!(unknown.need, Need::Kind);
    assert_eq!(unknown.link, CELL_PAGE_URL);
}

// ---- a look ----

#[test]
fn looks_at_every_source() {
    let (h, _, files) = setup();
    let net = Net::new();
    // never looked: not due until the list is first opened
    assert!(!h.is_due(now(), CET));
    let r = h.run_with(&net, now(), CET).unwrap();
    assert!(r.ran && !r.failed, "{r:?}");
    assert_eq!(r.problem, None);
    let v = h.view(now(), CET);
    let count = |s: &str| of(&v, s).len();
    assert_eq!(count("guardian"), 4, "{:?}", of(&v, "guardian"));
    // Fokus: only its free piece
    assert_eq!(
        of(&v, "fokus")
            .iter()
            .map(|x| x.link.as_str())
            .collect::<Vec<_>>(),
        [FOKUS_FREE_URL]
    );
    // Di: the free debate piece and the free editorial; not the paid ones
    let di: Vec<String> = of(&v, "di").iter().map(|x| x.link.clone()).collect();
    assert_eq!(di.len(), 2, "{di:?}");
    assert!(di.contains(&DI_FREE_URL.to_string()) && di.contains(&DI_LEDARE_URL.to_string()));
    let free = of(&v, "di")
        .into_iter()
        .find(|x| x.link == DI_FREE_URL)
        .unwrap();
    assert_eq!(
        free.title,
        "”Framtiden är inte en prognos – den är ett resultat”"
    );
    assert_eq!(free.byline, "Anna Andersson and Erik Berg · Debatt");
    assert_eq!(count("nrk"), 20);
    assert_eq!(net.calls_to("nrk.no"), 1);
    // VG's free piece is older than the window. Only one Aftenposten editorial is free.
    assert_eq!(count("vg"), 0);
    assert_eq!(
        of(&v, "aftenposten")
            .iter()
            .map(|x| x.link.as_str())
            .collect::<Vec<_>>(),
        [AFTENPOSTEN_LEDER_URL]
    );
    // Nature: three in the window (the fourth is 10 days and 12 hours old)
    assert_eq!(count("nature"), 3);
    assert_eq!(count("science"), 4);
    // Cell: the two Previews and the Commentary its page named
    assert_eq!(count("cell"), 3);
    assert_eq!(r.found, 38);
    assert!(
        of(&v, "science").iter().all(|x| x.may_need_access)
            && of(&v, "cell").iter().all(|x| x.may_need_access)
    );
    assert!(of(&v, "nature")
        .iter()
        .all(|x| !x.may_need_access && !x.doi.is_empty()));
    // newest first
    let dates: Vec<String> = v.items.iter().map(|x| x.date.clone()).collect();
    let mut sorted = dates.clone();
    sorted.sort_by(|a, b| b.cmp(a));
    assert_eq!(dates, sorted);
    assert_eq!(
        v.subtitle,
        "The Guardian, Fokus, Di and 8 more · last 10 days"
    );
    assert_eq!(v.items[0].when.as_deref(), Some("30 Dec (today)"));
    // the pages opened are remembered, kept or not
    let s = h.state();
    assert_eq!(
        s.checked
            .get(&webmeta::url_key(FOKUS_PAID_URL))
            .map(|c| c.kept),
        Some(false)
    );
    assert_eq!(
        s.checked
            .get(&webmeta::url_key(FOKUS_FREE_URL))
            .map(|c| c.kept),
        Some(true)
    );
    assert_eq!(
        s.checked
            .get(&webmeta::url_key(CELL_PAGE_URL))
            .map(|c| c.kept),
        Some(true)
    );
    assert_eq!(net.calls(FOKUS_PAID_URL), 1);
    // the Guardian's, Nature's and Science's pieces aren't opened
    assert_eq!(net.calls_to("theguardian.com"), 1);
    assert_eq!(net.calls_to("science.org"), 1);

    // the next look: only Aftenposten has more pages to check, nothing new
    net.clear();
    let r = h.run_with(&net, now() + time::HOUR_MS, CET).unwrap();
    assert_eq!(r.found, 0);
    assert_eq!(
        net.calls(FOKUS_PAID_URL)
            + net.calls(FOKUS_FREE_URL)
            + net.calls(DI_FREE_URL)
            + net.calls(CELL_PAGE_URL),
        0
    );
    // a list that changed is read again, but what it offered isn't offered again
    net.set(FOKUS_POSTS, FOKUS, "\"v2\"");
    net.clear();
    let r = h.run_with(&net, now() + 2 * time::HOUR_MS, CET).unwrap();
    assert_eq!(r.found, 0);
    assert_eq!(net.calls(FOKUS_POSTS), 1);
    assert_eq!(
        net.calls_to("fokus.se/sticket") + net.calls_to("fokus.se/kronika"),
        0
    );
    let _ = files;
}

/// Net, but Fokus's first article never comes until the test lets it.
struct SlowFokus {
    net: Net,
    go: Mutex<std::sync::mpsc::Receiver<()>>,
}

impl Fetcher for SlowFokus {
    fn fetch(
        &self,
        url: &str,
        etag: &str,
        modified: &str,
        limit: Duration,
    ) -> Result<ConditionalPage> {
        if url.starts_with("https://www.fokus.se/") && url != FOKUS_POSTS {
            let _ = self
                .go
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(20));
        }
        self.net.fetch(url, etag, modified, limit)
    }
}

impl Transport for SlowFokus {
    fn pause(&self, _: Duration) {}
    fn fetch_signed(
        &self,
        url: &url::Url,
        cookie: &str,
        etag: &str,
        modified: &str,
        limit: Duration,
    ) -> Result<ConditionalPage> {
        self.net.fetch_signed(url, cookie, etag, modified, limit)
    }
}

/// The app may be suspended before the slowest source is done: what the others gave is saved.
#[test]
fn a_source_is_saved_when_it_is_done_and_the_look_stays_due_until_all_are() {
    let (h, _lib, files) = setup();
    let (go, wait) = std::sync::mpsc::channel();
    let net = SlowFokus {
        net: Net::new(),
        go: Mutex::new(wait),
    };
    std::thread::scope(|sc| {
        let look = sc.spawn(|| h.run_with(&net, now(), CET).unwrap());
        let mut early = read(&files);
        for _ in 0..500 {
            early = read(&files);
            if early.items.iter().any(|r| r.source == "guardian")
                && early.items.iter().any(|r| r.source == "nrk")
            {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(early.items.iter().any(|r| r.source == "guardian"));
        assert!(early.items.iter().any(|r| r.source == "nrk"));
        assert!(!early.items.iter().any(|r| r.source == "fokus"));
        assert_eq!(early.last_run, None, "not done yet");
        drop(go);
        let r = look.join().unwrap();
        assert!(r.ran && !r.failed);
        assert_eq!(r.found as usize, read(&files).items.len());
    });
    let done = read(&files);
    assert!(done.items.iter().any(|r| r.source == "fokus"));
    assert_eq!(done.last_run, Some(now()));
}

#[test]
fn di_is_asked_gently() {
    let (h, _, files) = setup();
    let net = Net::new();
    // a debate page with twelve pieces (all paid): at most eight opened in a look
    let links: String = (1..=12)
        .map(|i| format!(r#"<a href="/debatt/piece-number-{i}/">x</a>"#))
        .collect();
    net.set(
        DI_DEBATT,
        &format!("<html><body>{links}</body></html>"),
        "\"d1\"",
    );
    let only = |on: &[&str]| {
        for s in Source::ALL {
            set_source(&files, s.id(), on.contains(&s.id())).unwrap();
        }
    };
    only(&["di"]);
    let pages = |net: &Net| {
        net.calls
            .lock()
            .unwrap()
            .iter()
            .filter(|c| c.contains("/debatt/piece-number-") || c.contains("/ledare/"))
            .count()
    };
    h.run_with(&net, now(), CET).unwrap();
    // the editorial (the newest) and seven debate pieces
    assert_eq!(pages(&net), DI_CHECKS);
    assert_eq!(net.calls(DI_LEDARE_URL), 1);
    // the rest wait for the next look, which asks the list in full (not 304)
    assert!(!LocalState::read(&files).validators.contains_key(DI_DEBATT));
    net.clear();
    h.run_with(&net, now() + time::HOUR_MS, CET).unwrap();
    // the five left; the editorial isn't opened again
    assert_eq!(pages(&net), 5);
    assert_eq!(net.calls(DI_LEDARE_URL), 0);
}

#[test]
fn di_refusing_stops_it_for_the_day() {
    let (h, _, files) = setup();
    let net = Net::new();
    for s in Source::ALL {
        set_source(&files, s.id(), s == Source::Di || s == Source::Guardian).unwrap();
    }
    net.refuse(DI_FREE_URL, 406);
    let r = h.run_with(&net, now(), CET).unwrap();
    assert!(!r.failed);
    let p = r.problem.unwrap();
    assert!(
        p.starts_with("Di: www.di.se answered HTTP 406; it isn’t asked again today"),
        "{p}"
    );
    // nothing more was asked of Di after it refused (its two lists, the editorial, then the
    // refused page)
    assert_eq!(net.calls_to("di.se"), 4);
    // the Guardian's pieces are in
    assert_eq!(of(&h.view(now(), CET), "guardian").len(), 4);
    assert_eq!(h.view(now(), CET).problem.as_deref(), Some(p.as_str()));
    // later today: Di isn't asked
    net.clear();
    h.run_with(&net, now() + 3 * time::HOUR_MS, CET).unwrap();
    assert_eq!(net.calls_to("di.se"), 0);
    assert_eq!(net.calls_to("theguardian.com"), 1);
    // tomorrow it is, and the refused page is asked again (it wasn't looked at)
    net.clear();
    net.status.lock().unwrap().clear();
    h.run_with(&net, now() + time::DAY_MS, CET).unwrap();
    assert_eq!(net.calls(DI_FREE_URL), 1);
    assert!(of(&h.view(now() + time::DAY_MS, CET), "di")
        .iter()
        .any(|x| x.link == DI_FREE_URL));
    // a refused list stops Di too
    let (h, _, files) = setup();
    for s in Source::ALL {
        set_source(&files, s.id(), s == Source::Di).unwrap();
    }
    let net = Net::new();
    net.refuse(DI_DEBATT, 403);
    let r = h.run_with(&net, now(), CET).unwrap();
    assert!(r.failed);
    assert_eq!(net.calls_to("di.se"), 1);
    assert!(LocalState::read(&files).paused_until["di"] > now());
}

#[test]
fn vg_and_aftenposten_each_check_eight_pages_at_a_time() {
    let (h, _, files) = setup();
    for s in Source::ALL {
        set_source(
            &files,
            s.id(),
            matches!(s, Source::Vg | Source::Aftenposten),
        )
        .unwrap();
    }
    let net = Net::new();
    let links: String = (1..=12)
        .map(|i| format!(r#"<a href="/nyheter/i/id{i}/piece-{i}">x</a>"#))
        .collect();
    net.set(VG_MENINGER, &links, "\"vg1\"");
    h.run_with(&net, now(), CET).unwrap();
    assert_eq!(net.calls_to("vg.no/nyheter/"), 8);
    assert_eq!(net.calls_to("aftenposten.no/meninger/"), 8);
    assert_eq!(net.calls(AFTENPOSTEN_PAID_URL), 1);
    assert!(!LocalState::read(&files)
        .validators
        .contains_key(VG_MENINGER));
    assert!(!LocalState::read(&files)
        .validators
        .contains_key(AFTENPOSTEN_FEED));
    net.clear();
    h.run_with(&net, now() + time::HOUR_MS, CET).unwrap();
    assert_eq!(net.calls_to("vg.no/nyheter/"), 4);
    assert_eq!(net.calls_to("aftenposten.no/meninger/"), 8);
    assert_eq!(net.calls(AFTENPOSTEN_PAID_URL), 0);
    assert!(LocalState::read(&files)
        .validators
        .contains_key(VG_MENINGER));
}

#[test]
fn vg_and_aftenposten_pause_independently_on_a_refused_page_or_list() {
    for (list, first, other) in [
        (VG_MENINGER, VG_FIRST_URL, AFTENPOSTEN_FEED),
        (AFTENPOSTEN_FEED, AFTENPOSTEN_PAID_URL, VG_MENINGER),
    ] {
        for (refused, status) in [(first, 429), (list, 403)] {
            let (h, _, files) = setup();
            for s in Source::ALL {
                set_source(
                    &files,
                    s.id(),
                    matches!(s, Source::Vg | Source::Aftenposten | Source::Di),
                )
                .unwrap();
            }
            let net = Net::new();
            net.refuse(refused, status);
            let r = h.run_with(&net, now(), CET).unwrap();
            assert!(!r.failed);
            assert!(r.problem.unwrap().contains(&format!(
                "answered HTTP {status}; it isn’t asked again today"
            )));
            assert_eq!(
                net.calls_to(&host(list)),
                if refused == list { 1 } else { 2 }
            );
            // Retry just before local midnight, then at midnight. The refused page wasn't cached.
            let midnight = at("2026-12-24T23:00:00Z");
            net.status.lock().unwrap().clear();
            net.clear();
            h.run_with(&net, midnight - 1, CET).unwrap();
            assert_eq!(net.calls_to(&host(list)), 0);
            assert_eq!(net.calls(other), 1);
            assert_eq!(net.calls(DI_DEBATT), 1);
            net.clear();
            h.run_with(&net, midnight, CET).unwrap();
            assert_eq!(net.calls(list), 1);
            assert_eq!(net.calls(first), 1);
        }
    }
}

#[test]
fn failures_are_said_and_the_look_stays_due() {
    let (h, _, files) = setup();
    let net = Net::new();
    for s in Source::ALL {
        set_source(
            &files,
            s.id(),
            s == Source::Guardian || s == Source::Science,
        )
        .unwrap();
    }
    net.refuse(SCIENCE_FEED, 503);
    let r = h.run_with(&net, now(), CET).unwrap();
    assert!(!r.failed);
    assert_eq!(
        r.problem.as_deref(),
        Some("Science: www.science.org answered HTTP 503.")
    );
    net.refuse(GUARDIAN_FEED, 500);
    let before = h.state().last_run;
    let r = h.run_with(&net, now() + time::HOUR_MS, CET).unwrap();
    assert!(r.failed);
    assert!(r
        .problem
        .unwrap()
        .starts_with("Couldn’t reach the opinion pages."));
    assert_eq!(h.state().last_run, before);
}

#[test]
fn not_for_me_can_be_undone() {
    let (h, _, _) = setup();
    let net = Net::new();
    h.run_with(&net, now(), CET).unwrap();
    let keys = || -> Vec<String> {
        let v = h.view(now(), CET);
        v.items.into_iter().map(|x| x.key).collect()
    };
    let before = keys();
    let (a, b) = (before[1].clone(), before[2].clone());
    h.dismiss(a.clone()).unwrap();
    h.dismiss(b.clone()).unwrap();
    assert_eq!(keys().len(), before.len() - 2);
    // a look in between doesn't bring them back, and doesn't stop Undo
    h.run_with(&net, now(), CET).unwrap();
    assert_eq!(keys().len(), before.len() - 2);
    h.undo_dismiss(b.clone()).unwrap();
    assert!(keys().contains(&b) && !keys().contains(&a));
    h.undo_dismiss(a.clone()).unwrap();
    assert_eq!(keys(), before, "each at its old place");
    // twice, or a piece never dismissed: nothing
    h.undo_dismiss(a).unwrap();
    h.undo_dismiss("nothing".into()).unwrap();
    assert_eq!(keys(), before);
}

#[test]
fn not_for_me_and_sources_off() {
    let (h, _, files) = setup();
    let net = Net::new();
    h.run_with(&net, now(), CET).unwrap();
    let g = of(&h.view(now(), CET), "guardian");
    h.dismiss(g[0].key.clone()).unwrap();
    assert!(!h.view(now(), CET).items.iter().any(|x| x.key == g[0].key));
    // the feed read again in full: the piece isn't offered again
    net.set(GUARDIAN_FEED, GUARDIAN, "\"g2\"");
    h.run_with(&net, now() + time::HOUR_MS, CET).unwrap();
    assert!(!h.view(now(), CET).items.iter().any(|x| x.key == g[0].key));
    assert_eq!(of(&h.view(now(), CET), "guardian").len(), 3);
    // a source off: its pieces aren't shown and it isn't asked
    h.set_source("guardian".into(), false).unwrap();
    let v = h.view(now(), CET);
    assert!(of(&v, "guardian").is_empty());
    assert!(!v.sources.iter().find(|s| s.id == "guardian").unwrap().on);
    assert!(!v.subtitle.contains("Guardian"));
    net.clear();
    h.run_with(&net, now() + 2 * time::HOUR_MS, CET).unwrap();
    assert_eq!(net.calls_to("theguardian.com"), 0);
    // on again: shown again, and its feed asked in full next time
    h.set_source("guardian".into(), true).unwrap();
    assert_eq!(of(&h.view(now(), CET), "guardian").len(), 3);
    assert!(!LocalState::read(&files)
        .validators
        .contains_key(GUARDIAN_FEED));
    assert!(h.set_source("nyt".into(), true).is_err());
    // every source off: nothing to look at
    for s in Source::ALL {
        h.set_source(s.id().into(), false).unwrap();
    }
    assert!(!h.run_with(&net, now(), CET).unwrap().ran);
    assert!(!h.is_due(now() + 2 * time::DAY_MS, CET));
}

#[test]
fn swedish_papers_list_their_free_editorials_and_debate() {
    let (h, _, _) = setup();
    let net = Net::new();
    for s in Source::ALL {
        let on = matches!(s, Source::Svd | Source::Aftonbladet);
        h.set_source(s.id().into(), on).unwrap();
    }
    net.set(
        SVD_LISTS[0],
        r#"<a href="https://www.svd.se/a/aa1/fri" data-track-access-level="Free" data-track-name="Fritt &amp; bra">x</a>
        <a data-track-access-level="Free" href="https://www.svd.se/a/aa1/fri">again</a>
        <a href="https://www.svd.se/a/bb2/betald" data-track-access-level="Paid" data-track-name="Betald">x</a>
        <a href="https://www.svd.se/a/cc3/andrad" data-track-access-level="Free" data-track-name="Nu betald">x</a>
        <a href="https://www.svd.se/a/dd4/tipsa">Tipsa oss</a>"#,
        "",
    );
    let page = |extra: &str| {
        format!(
            r#"<html><title>Fritt</title><script type="application/ld+json">{{"@type":"NewsArticle",{extra}"datePublished":"2026-12-24T05:00:00Z"}}</script></html>"#
        )
    };
    net.set("https://www.svd.se/a/aa1/fri", &page(""), "");
    net.set(
        "https://www.svd.se/a/cc3/andrad",
        &page(r#""isAccessibleForFree":false,"#),
        "",
    );
    net.set(
        AFTONBLADET_FEEDS[1],
        r#"<rss version="2.0"><channel><title>Debatt</title>
        <item><title> En replik</title><link>https://www.aftonbladet.se/debatt/a/x1/en-replik?utm_medium=rss</link><pubDate>Thu, 24 Dec 2026 05:00:00 GMT</pubDate></item>
        <item><title>Sport</title><link>https://www.aftonbladet.se/sportbladet/a/x2/sport</link><pubDate>Thu, 24 Dec 2026 05:00:00 GMT</pubDate></item>
        <item><title> </title><link>https://www.aftonbladet.se/debatt/a/x3</link><pubDate>Thu, 24 Dec 2026 05:00:00 GMT</pubDate></item>
        </channel></rss>"#,
        "",
    );
    let r = h.run_with(&net, now(), CET).unwrap();
    assert_eq!((r.found, r.problem), (2, None));
    let v = h.view(now(), CET);
    let svd = &of(&v, "svd")[0];
    assert_eq!(
        (svd.source.as_str(), svd.title.as_str()),
        ("SvD", "Fritt & bra")
    );
    assert_eq!(svd.kind, "Ledare");
    assert_eq!(svd.date, "2026-12-24");
    assert_eq!(
        net.calls("https://www.svd.se/a/bb2/betald"),
        0,
        "paid: never opened"
    );
    let ab = &of(&v, "aftonbladet")[0];
    assert_eq!(ab.link, "https://www.aftonbladet.se/debatt/a/x1/en-replik");
    assert_eq!(
        (ab.title.as_str(), ab.kind.as_str()),
        ("En replik", "Debatt")
    );
    assert_eq!(
        net.calls_to("www.aftonbladet.se"),
        0,
        "its feed says enough"
    );
}

#[test]
fn norwegian_sources_round_trip_and_tag_their_pieces() {
    let (h, lib, files) = setup();
    let net = Net::new();
    // Both saved VG pieces are from 10 December.
    let now = at("2026-12-11T12:00:00Z");
    let sources = [
        ("nrk", "NRK Ytring", NRK_FEED),
        ("vg", "VG", VG_MENINGER),
        ("aftenposten", "Aftenposten", AFTENPOSTEN_FEED),
    ];
    let initial = h.view(now, CET);
    assert_eq!(initial.sources.len(), 11);
    for (id, name, _) in sources {
        assert!(initial
            .sources
            .iter()
            .any(|s| s.id == id && s.name == name && s.on));
    }
    // One free editorial and one page without a flag (only VG treats that as free).
    let feed = format!(
        r#"<rss><channel>
        <item><title>Alvorlig svikt fra Justisdepartementet</title><link>{AFTENPOSTEN_LEDER_URL}</link></item>
        <item><title>Unknown</title><link>https://www.aftenposten.no/meninger/debatt/i/id/test</link></item>
        </channel></rss>"#
    );
    net.set(AFTENPOSTEN_FEED, &feed, "\"a1\"");
    net.set(
        "https://www.aftenposten.no/meninger/debatt/i/id/test",
        "<html><title>Unknown</title></html>",
        "",
    );
    h.run_with(&net, now, CET).unwrap();
    let v = h.view(now, CET);
    let vg = of(&v, "vg");
    assert_eq!(vg.len(), 1);
    assert_eq!(vg[0].link, VG_FREE_URL);
    assert_eq!(vg[0].title, "For en dame!");
    assert_eq!(vg[0].byline, "Ayesha Wolasmal · Kommentar");
    assert_eq!(of(&v, "aftenposten").len(), 1);
    assert_eq!(of(&v, "aftenposten")[0].kind, "Leder");
    for (id, name, list) in sources {
        let piece = &of(&v, id)[0];
        assert_eq!(piece.source, name);
        assert!(!piece.may_need_access);
        let p = lib
            .add_paper(
                PaperMeta {
                    title: piece.title.clone(),
                    url: piece.link.clone(),
                    ..Default::default()
                },
                None,
                None,
                None,
            )
            .unwrap();
        h.filed(piece.key.clone(), p.id.clone()).unwrap();
        assert_eq!(lib.paper(p.id).unwrap().tags, [name]);
        h.set_source(id.into(), false).unwrap();
        assert!(LocalState::read(&files).validators.contains_key(list));
    }
    let off = h.view(now, CET);
    net.clear();
    h.run_with(&net, now, CET).unwrap();
    for (id, _, list) in sources {
        assert!(off.sources.iter().any(|s| s.id == id && !s.on));
        assert!(of(&off, id).is_empty());
        assert_eq!(net.calls(list), 0);
        h.set_source(id.into(), true).unwrap();
        assert!(!LocalState::read(&files).validators.contains_key(list));
        assert_eq!(of(&h.view(now, CET), id).len(), of(&v, id).len());
    }
    assert!(h.state().off.is_empty());
}

#[test]
fn a_piece_read_is_filed() {
    let (h, lib, _) = setup();
    let net = Net::new();
    h.run_with(&net, now(), CET).unwrap();
    let v = h.view(now(), CET);
    let g = of(&v, "guardian")[0].clone();
    // a piece without a DOI is read as a web page; with one, added by its DOI
    assert!(h.item_meta(g.key.clone()).is_none());
    let n = of(&v, "nature")[0].clone();
    let m = h.item_meta(n.key.clone()).unwrap();
    assert_eq!(m.doi, n.doi);
    assert_eq!(m.journal, "Nature");
    let p = lib
        .add_paper(
            PaperMeta {
                title: g.title.clone(),
                url: g.link.clone(),
                ..Default::default()
            },
            None,
            None,
            None,
        )
        .unwrap();
    h.filed(g.key.clone(), p.id.clone()).unwrap();
    assert!(lib.collections().is_empty());
    let paper = lib.paper(p.id.clone()).unwrap();
    assert!(paper.collections.is_empty());
    assert_eq!(paper.tags, ["The Guardian"]);
    assert_eq!(
        h.item(g.key.clone(), now(), CET).unwrap().in_library,
        Some(p.id.clone())
    );
    // Filing a DOI also leaves the library folder-free.
    let p2 = lib
        .add_paper(
            PaperMeta {
                title: n.title.clone(),
                doi: n.doi.clone(),
                ..Default::default()
            },
            None,
            None,
            None,
        )
        .unwrap();
    h.filed(n.key.clone(), p2.id.clone()).unwrap();
    assert!(lib.collections().is_empty());
    assert_eq!(lib.paper(p2.id).unwrap().tags, ["Nature"]);
}

#[test]
fn due_once_a_day_after_the_first_look() {
    let (h, _, files) = setup();
    let net = Net::new();
    assert!(!files.state_path().exists());
    // 2026-12-24T12:00Z is 13:00 here: today's morning look is done once it has looked
    h.run_with(&net, now(), CET).unwrap();
    assert!(!h.is_due(now() + time::HOUR_MS, CET));
    // tomorrow at 07:00 here (06:00Z)
    let tomorrow = at("2026-12-25T06:00:00Z");
    assert!(!h.is_due(tomorrow - 60_000, CET));
    assert!(h.is_due(tomorrow, CET));
}

#[test]
fn state_round_trips_and_keeps_unknown_fields() {
    let (h, _, files) = setup();
    let net = Net::new();
    h.run_with(&net, now(), CET).unwrap();
    let mut v: Value =
        serde_json::from_str(&std::fs::read_to_string(files.library.join(FILE)).unwrap()).unwrap();
    v["fromANewerApp"] = Value::Bool(true);
    std::fs::write(files.library.join(FILE), serde_json::to_vec(&v).unwrap()).unwrap();
    h.dismiss("nothing".into()).unwrap();
    let back: Value =
        serde_json::from_str(&std::fs::read_to_string(files.library.join(FILE)).unwrap()).unwrap();
    assert_eq!(back["fromANewerApp"], Value::Bool(true));
    assert!(back["checked"].as_object().unwrap().len() >= 8);
}

const HOME: &str = "https://daily.test/ideas/";
const RSS: &str = "https://daily.test/columns/feed.xml";
const WITH_FEED: &str = include_str!("../testdata/opinion/with-feed.html");
const WITHOUT_FEED: &str = include_str!("../testdata/opinion/without-feed.html");
const DAILY: &str = r#"<rss version="2.0"><channel><title>Daily Columns</title>
    <item><link>https://daily.test/free</link><title>Free</title></item>
    <item><link>https://daily.test/paid</link><title>Paid</title></item>
    </channel></rss>"#;

fn just_sites() -> (TestFeed, Net) {
    let (feed, _, files) = setup();
    change(&files, |s| {
        s.off = Source::ALL.iter().map(|src| src.id().to_owned()).collect()
    })
    .unwrap();
    let net = Net::new();
    net.set(HOME, WITH_FEED, "home");
    net.set(RSS, DAILY, "v1");
    net.set(
        "https://daily.test/free",
        "<title>A free page with no flag</title>",
        "",
    );
    net.set("https://daily.test/paid", DI_PAID, "");
    (feed, net)
}

#[test]
fn add_site_discovers_alternate_and_tags_only_free_articles() {
    let (feed, net) = just_sites();
    let site = feed.add_site_with(&net, HOME).unwrap();
    assert_eq!(site.name, "Daily Columns");
    assert_eq!(site.url, HOME);
    assert_eq!(site.list_url, RSS);
    assert_eq!(site.kind, SiteKind::Feed);
    assert!(site.on && !site.login);
    assert_eq!(net.calls_to("daily.test"), 2);
    assert_eq!(feed.add_site_with(&net, RSS).unwrap(), site);
    assert_eq!(feed.list_sites(), std::slice::from_ref(&site));
    assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 1);
    let v = feed.view(now(), CET);
    assert_eq!(v.items.len(), 1);
    let item = &v.items[0];
    assert_eq!(item.title, "Free");
    assert_eq!(item.source, site.name);
    assert!(!item.subscription);
    assert!(feed.is_due(now() + time::DAY_MS, CET));
    let paper = feed
        .lib
        .add_paper(
            PaperMeta {
                title: item.title.clone(),
                url: item.link.clone(),
                ..Default::default()
            },
            None,
            None,
            None,
        )
        .unwrap();
    feed.filed(item.key.clone(), paper.id.clone()).unwrap();
    assert_eq!(feed.lib.paper(paper.id).unwrap().tags, [site.name]);
    assert!(feed.lib.collections().is_empty());
    feed.set_source(site.id.clone(), false).unwrap();
    assert!(!feed.list_sites()[0].on);
    assert!(feed.view(now(), CET).items.is_empty());
    net.clear();
    assert!(!feed.run_with(&net, now(), CET).unwrap().ran);
    assert_eq!(net.calls(RSS), 0);
    feed.set_source(site.id.clone(), true).unwrap();
    assert_eq!(feed.view(now(), CET).items.len(), 1);
    feed.remove_site(site.id).unwrap();
    assert!(feed.list_sites().is_empty());
    assert!(feed.item(item.key.clone(), now(), CET).is_none());
    assert!(feed.state().checked.is_empty());
}

#[test]
fn the_ai_group_goes_on_and_off_in_one_go_and_uses_a_site_already_added() {
    const NORMAL: &str = "https://www.normaltech.ai/feed";
    let (feed, net) = just_sites();
    let rss = |host: &str| {
        format!(
            r#"<rss version="2.0"><channel><title>Mine</title>
            <item><link>https://{host}/p/a-piece</link><title>On {host}</title></item></channel></rss>"#
        )
    };
    for (host, list) in [
        ("www.normaltech.ai", NORMAL),
        (
            "www.oneusefulthing.org",
            "https://www.oneusefulthing.org/feed",
        ),
        (
            "www.hyperdimensional.co",
            "https://www.hyperdimensional.co/feed",
        ),
        (
            "www.techpolicy.press",
            "https://www.techpolicy.press/rss/feed.xml",
        ),
    ] {
        net.set(list, &rss(host), "v1");
        net.set(
            &format!("https://{host}/p/a-piece"),
            "<title>Free</title>",
            "",
        );
    }
    let group = feed.list_groups().remove(0);
    assert_eq!((group.id.as_str(), group.sites.len()), ("ai", 4));
    assert!(
        group.on == 0 && feed.list_sites().is_empty(),
        "off at first"
    );

    let mine = feed.add_site_with(&net, NORMAL).unwrap();
    assert_eq!(feed.list_groups()[0].on, 1);
    feed.set_group("ai".into(), true).unwrap();
    feed.set_group("ai".into(), true).unwrap();
    assert_eq!(feed.list_groups()[0].on, 4);
    let sites = feed.list_sites();
    assert_eq!(sites.len(), 4, "none twice");
    assert_eq!(sites[0], mine);
    assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 4);

    feed.set_source("ai-hyperdimensional".into(), false)
        .unwrap();
    assert_eq!(feed.list_groups()[0].on, 3);
    assert_eq!(feed.view(now(), CET).items.len(), 3);
    feed.set_group("ai".into(), true).unwrap();
    assert_eq!(feed.view(now(), CET).items.len(), 4);

    feed.set_group("ai".into(), false).unwrap();
    assert!(feed.view(now(), CET).items.is_empty());
    assert!(feed.list_sites().iter().all(|s| !s.on));
    net.clear();
    assert!(!feed.run_with(&net, now(), CET).unwrap().ran);
    feed.remove_site("ai-techpolicypress".into()).unwrap();
    feed.set_group("ai".into(), true).unwrap();
    assert_eq!(feed.list_sites().len(), 4, "a removed one comes back");
    assert!(feed.set_group("none".into(), true).is_err());
}

#[test]
fn add_site_finds_atom_at_common_path() {
    let (feed, net) = just_sites();
    net.set(HOME, WITHOUT_FEED, "home");
    let atom = "https://daily.test/atom.xml";
    net.set(
        atom,
        r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Ideas</title>
        <entry><title>Essay</title><link href="/free"/></entry></feed>"#,
        "atom",
    );
    let site = feed.add_site_with(&net, HOME).unwrap();
    assert_eq!(site.kind, SiteKind::Feed);
    assert_eq!(site.list_url, atom);
    assert_eq!(site.name, "Ideas");
    assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 1);
}

#[test]
fn add_site_watches_article_links_when_no_feed_exists() {
    let (feed, net) = just_sites();
    net.set(HOME, WITHOUT_FEED, "home");
    let site = feed.add_site_with(&net, HOME).unwrap();
    assert_eq!(site.kind, SiteKind::Page);
    assert_eq!(site.name, "Debate & Ideas");
    assert_eq!(site.list_url, HOME);
    for path in ["feed", "rss", "rss.xml", "atom.xml"] {
        assert_eq!(net.calls(&format!("https://daily.test/{path}")), 1);
    }
    let slug = "https://daily.test/debate/the-case-for-a-longer-weekend";
    let short = "https://daily.test/debate/i/abc123/";
    net.set(slug, "<title>Weekends</title>", "");
    net.set(short, DI_PAID, "");
    net.clear();
    let report = feed.run_with(&net, now(), CET).unwrap();
    assert_eq!(report.found, 1);
    assert_eq!(*net.calls.lock().unwrap(), [HOME, slug, short]);
    assert_eq!(feed.view(now(), CET).items[0].link, slug);
}

#[derive(Default)]
struct Cookies(Mutex<Vec<String>>);

impl CookieSource for Cookies {
    fn cookie_header(&self, host: String) -> Option<String> {
        self.0.lock().unwrap().push(host);
        Some("session=test-secret".into())
    }
}

#[test]
fn login_rechecks_paid_pages_and_scopes_cookies_to_the_signed_in_origin() {
    let (feed, net) = just_sites();
    let cookies = Arc::new(Cookies::default());
    feed.set_cookie_source(Some(cookies.clone()));
    let site = feed.add_site_with(&net, HOME).unwrap();
    feed.run_with(&net, now(), CET).unwrap();
    assert!(cookies.0.lock().unwrap().is_empty());
    assert_eq!(feed.view(now(), CET).items.len(), 1);
    feed.set_login(site.id.clone(), true).unwrap();
    assert!(feed.list_sites()[0].login);
    assert!(feed.view(now(), CET).items[0].subscription);
    feed.set_source("guardian".into(), true).unwrap();
    let r = feed.run_with(&net, now(), CET).unwrap();
    assert!(!r.failed);
    let items = of(&feed.view(now(), CET), &site.id);
    assert_eq!(items.len(), 2);
    assert_eq!(net.calls("https://daily.test/free"), 1);
    assert!(items.iter().all(|i| i.subscription));
    assert!(items.iter().any(|i| i.title == "Paid"));
    // whether this device is signed in, then the list and the paid page
    assert_eq!(*cookies.0.lock().unwrap(), ["daily.test"; 3]);
    let expected = [RSS, "https://daily.test/paid"]
        .map(|u| (u.to_string(), "session=test-secret".to_string()));
    assert_eq!(*net.signed.lock().unwrap(), expected);
    for file in [path(&feed.files), feed.files.local.join("ting-local.json")] {
        assert!(!std::fs::read_to_string(file)
            .unwrap()
            .contains("test-secret"));
    }
    let signed = &feed.list_sites()[0];
    let fetcher = SiteFetcher::new(&net, &feed, Source::User(signed));
    for url in [
        "https://unrelated.test/a",
        "https://daily.test:8080/a",
        "http://daily.test/a",
    ] {
        let _ = fetcher.fetch(url, "", "", PAGE_LIMIT);
    }
    assert_eq!(cookies.0.lock().unwrap().len(), 3);
    feed.set_login(site.id.clone(), false).unwrap();
    // A worker created before logout must stop using cookies, too.
    assert!(fetcher.fetch(RSS, "", "", PAGE_LIMIT).is_err());
    feed.run_with(&net, now(), CET).unwrap();
    let items = of(&feed.view(now(), CET), &site.id);
    assert_eq!(items.len(), 1);
    assert!(!items[0].subscription);
    assert_eq!(net.signed.lock().unwrap().len(), 2);
}

/// The login comes with the library to a second device, the cookies don't.
#[test]
fn a_device_without_the_cookies_lists_only_the_free_pieces_of_a_signed_in_site() {
    let (feed, net) = just_sites();
    let site = feed.add_site_with(&net, HOME).unwrap();
    feed.set_login(site.id.clone(), true).unwrap();
    assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 1);
    let items = of(&feed.view(now(), CET), &site.id);
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].title, "Free");
    assert!(!items[0].subscription);
    assert!(net.signed.lock().unwrap().is_empty());
    assert!(
        feed.list_sites()[0].login,
        "the other device stays signed in"
    );

    // signed in here too: the paid piece comes
    feed.set_cookie_source(Some(Arc::new(Cookies::default())));
    assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 1);
    let items = of(&feed.view(now(), CET), &site.id);
    assert!(items.iter().any(|i| i.title == "Paid" && i.subscription));
}

#[test]
fn user_sites_check_eight_pages_three_seconds_apart_and_resume() {
    for login in [false, true] {
        let (feed, net) = just_sites();
        let links: String = (0..12)
            .map(|i| {
                net.set(
                    &format!("https://daily.test/i/{i}/"),
                    "<title>Article</title>",
                    "",
                );
                format!(r#"<a href="/i/{i}/">Column {i}</a>"#)
            })
            .collect();
        net.set(HOME, &links, "unchanged");
        let site = feed.add_site_with(&net, HOME).unwrap();
        feed.set_login(site.id, login).unwrap();
        assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 8);
        assert_eq!(net.calls_to("/i/"), 8);
        assert_eq!(*net.pauses.lock().unwrap(), [Duration::from_secs(3); 7]);
        net.clear();
        assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 4);
        assert_eq!(net.calls_to("/i/"), 4);
        assert_eq!(net.calls("https://daily.test/i/0/"), 0);
        assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 0);
        assert_eq!(net.calls_to("/i/"), 4);
    }
}

#[test]
fn user_site_4xx_on_list_or_article_pauses_until_local_midnight() {
    for (url, code) in [(RSS, 403), ("https://daily.test/free", 429)] {
        let (feed, net) = just_sites();
        feed.add_site_with(&net, HOME).unwrap();
        net.refuse(url, code);
        let report = feed.run_with(&net, now(), CET).unwrap();
        assert!(report.problem.unwrap().contains(&format!("HTTP {code}")));
        assert_eq!(net.calls("https://daily.test/paid"), 0);
        net.status.lock().unwrap().clear();
        net.clear();
        let midnight = at("2026-12-24T23:00:00Z");
        feed.run_with(&net, midnight - 1, CET).unwrap();
        assert_eq!(net.calls(RSS), 0);
        assert_eq!(feed.run_with(&net, midnight, CET).unwrap().found, 1);
        assert_eq!(net.calls(url), 1);
    }
}

#[test]
fn login_changes_never_bring_back_a_dismissed_piece() {
    let (feed, net) = just_sites();
    feed.set_cookie_source(Some(Arc::new(Cookies::default())));
    let site = feed.add_site_with(&net, HOME).unwrap();
    feed.run_with(&net, now(), CET).unwrap();
    let free = &feed.view(now(), CET).items[0];
    feed.dismiss(free.key.clone()).unwrap();
    feed.set_login(site.id.clone(), true).unwrap();
    assert_eq!(feed.run_with(&net, now(), CET).unwrap().found, 1);
    let paid = &feed.view(now(), CET).items[0];
    assert!(paid.subscription && paid.title == "Paid");
    feed.set_login(site.id, false).unwrap();
    feed.run_with(&net, now(), CET).unwrap();
    assert!(feed.view(now(), CET).items.is_empty());
    assert_eq!(net.calls("https://daily.test/free"), 1);
}

#[test]
fn discovery_rejects_embedded_credentials_before_fetching() {
    let (feed, net) = just_sites();
    for url in [
        "https://reader:password@daily.test/",
        "https://daily.test/rss?token=secret",
        "file:///tmp/site",
    ] {
        assert!(feed.add_site_with(&net, url).is_err());
    }
    assert!(net.calls.lock().unwrap().is_empty());
    assert!(feed.list_sites().is_empty());
}
