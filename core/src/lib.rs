//! Ting's feed, backed by a Lunta library.

uniffi::setup_scaffolding!();
lunta_core::uniffi_reexport_scaffolding!();

mod fetch;
mod opinion;

pub use fetch::CookieSource;
pub use opinion::{
    Feed, OpinionItemView, OpinionReport, OpinionSourceView, OpinionView, Site, SiteKind,
};
