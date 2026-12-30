//! Anonymous requests use Readerkit. Its fetcher has no header hook, so only
//! requests carrying a cookie need a separate, origin-bound HTTP client.

use crate::opinion::{Feed, Site, Source};
use lunta_core::foryou::feeds::{Fetcher, NetFetcher};
use lunta_core::metadata::ConditionalPage;
use lunta_core::model::{CoreError, Result};
use std::sync::OnceLock;
use std::time::Duration;
use ureq::unversioned::resolver::{DefaultResolver, ResolvedSocketAddrs, Resolver};
use ureq::unversioned::transport::{DefaultConnector, NextTimeout};
use url::Url;

/// Implemented by the app. Return the Cookie header value alone, or nil.
/// A look may call this on multiple worker threads.
#[uniffi::export(with_foreign)]
pub trait CookieSource: Send + Sync {
    fn cookie_header(&self, host: String) -> Option<String>;
}

pub(crate) trait Transport: Fetcher {
    fn pause(&self, duration: Duration) {
        std::thread::sleep(duration);
    }

    fn fetch_signed(
        &self,
        url: &Url,
        cookie: &str,
        etag: &str,
        modified: &str,
        limit: Duration,
    ) -> Result<ConditionalPage>;
}

pub(crate) struct SiteFetcher<'a> {
    transport: &'a dyn Transport,
    login: Option<(Url, &'a Feed, &'a Site)>,
}

impl<'a> SiteFetcher<'a> {
    pub fn pause(&self, duration: Duration) {
        self.transport.pause(duration);
    }

    pub fn new(transport: &'a dyn Transport, feed: &'a Feed, source: Source<'a>) -> Self {
        let login = match source {
            Source::User(site) if site.login => Url::parse(&site.url).ok().map(|u| (u, feed, site)),
            _ => None,
        };
        Self { transport, login }
    }
}

impl Fetcher for SiteFetcher<'_> {
    fn fetch(
        &self,
        url: &str,
        etag: &str,
        modified: &str,
        limit: Duration,
    ) -> Result<ConditionalPage> {
        if let Some((home, feed, site)) = &self.login {
            let at = Url::parse(url).map_err(|_| CoreError::Invalid("Invalid site link".into()))?;
            if at.scheme() == "https"
                && at.origin() == home.origin()
                && at.username().is_empty()
                && at.password().is_none()
            {
                if let Some(cookie) = feed
                    .site_cookie(site, at.host_str().unwrap())?
                    .filter(|s| !s.is_empty())
                {
                    return self
                        .transport
                        .fetch_signed(&at, &cookie, etag, modified, limit);
                }
            }
        }
        self.transport.fetch(url, etag, modified, limit)
    }
}

// As in Lunta's public_agent, check the actual addresses used to connect.
#[derive(Debug)]
struct PublicOnly;

impl Resolver for PublicOnly {
    fn resolve(
        &self,
        uri: &ureq::http::Uri,
        config: &ureq::config::Config,
        timeout: NextTimeout,
    ) -> std::result::Result<ResolvedSocketAddrs, ureq::Error> {
        let addresses = DefaultResolver::default().resolve(uri, config, timeout)?;
        if addresses.is_empty() || addresses.iter().any(|a| private_ip(a.ip())) {
            return Err(ureq::Error::Io(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                "Not a public web address",
            )));
        }
        Ok(addresses)
    }
}

fn private_ip(ip: std::net::IpAddr) -> bool {
    use std::net::IpAddr;
    let v4 = |a: std::net::Ipv4Addr| {
        let o = a.octets();
        a.is_loopback()
            || a.is_private()
            || a.is_link_local()
            || a.is_unspecified()
            || a.is_broadcast()
            || a.is_multicast()
            || o[0] == 0
            || (o[0] == 100 && (64..128).contains(&o[1]))
            || (o[0] == 198 && (o[1] == 18 || o[1] == 19))
    };
    match ip {
        IpAddr::V4(a) => v4(a),
        IpAddr::V6(a) => {
            let s = a.segments();
            a.is_loopback()
                || a.is_unspecified()
                || a.is_multicast()
                || (s[0] & 0xfe00) == 0xfc00
                || (s[0] & 0xffc0) == 0xfe80
                || a.to_ipv4_mapped().is_some_and(v4)
        }
    }
}

fn agent() -> &'static ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        let tls = ureq::tls::TlsConfig::builder()
            .root_certs(ureq::tls::RootCerts::PlatformVerifier)
            .build();
        let config = ureq::Agent::config_builder()
            .tls_config(tls)
            .timeout_connect(Some(Duration::from_secs(8)))
            .http_status_as_error(false)
            .max_redirects(0)
            .build();
        ureq::Agent::with_parts(config, DefaultConnector::default(), PublicOnly)
    })
}

impl Transport for NetFetcher {
    fn fetch_signed(
        &self,
        url: &Url,
        cookie: &str,
        etag: &str,
        modified: &str,
        limit: Duration,
    ) -> Result<ConditionalPage> {
        let host = url.host_str().unwrap_or("the site");
        let mut at = url.clone();
        for _ in 0..=5 {
            let mut req = agent()
                .get(at.as_str())
                .header("User-Agent", "Ting/0.1")
                .header("Cookie", cookie);
            if !etag.is_empty() {
                req = req.header("If-None-Match", etag);
            }
            if !modified.is_empty() {
                req = req.header("If-Modified-Since", modified);
            }
            // Never put a request or its headers in a persisted error.
            let mut response = req
                .config()
                .timeout_global(Some(limit))
                .build()
                .call()
                .map_err(|_| CoreError::Network(format!("Couldn't open {host}")))?;
            let code = response.status().as_u16();
            let header = |key: &str| {
                response
                    .headers()
                    .get(key)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("")
                    .trim()
                    .to_string()
            };
            if matches!(code, 301 | 302 | 303 | 307 | 308) {
                let next = at
                    .join(&header("location"))
                    .map_err(|_| CoreError::Network(format!("Bad redirect from {host}")))?;
                if next.origin() != url.origin()
                    || !next.username().is_empty()
                    || next.password().is_some()
                {
                    return Err(CoreError::Network(format!(
                        "{host} redirected outside the signed-in site"
                    )));
                }
                at = next;
                continue;
            }
            if code != 304 && !(200..300).contains(&code) {
                return Err(CoreError::Network(format!("{host} answered HTTP {code}")));
            }
            let mut page = ConditionalPage {
                url: at.into(),
                not_modified: code == 304,
                content_type: header("content-type"),
                etag: header("etag"),
                last_modified: header("last-modified"),
                body: vec![],
            };
            if page.not_modified {
                if page.etag.is_empty() {
                    page.etag = etag.into();
                }
                if page.last_modified.is_empty() {
                    page.last_modified = modified.into();
                }
            } else {
                page.body = response
                    .body_mut()
                    .with_config()
                    .limit(10 * 1024 * 1024)
                    .read_to_vec()
                    .map_err(|_| CoreError::Network(format!("Couldn't read {host}")))?;
            }
            return Ok(page);
        }
        Err(CoreError::Network(format!(
            "{host} redirected too many times"
        )))
    }
}
