//! The Digests routes (RR-625): the personal digest library under
//! `<state root>/digests` and its background job
//! ([`relay_services::digests`]).

use relay_services::digests::{NewDigest, chat as digest_chat};
use relay_services::notes::chat;

use crate::daemon::Daemon;
use crate::failure::Outcome;
use crate::request::Request;
use crate::router::{Reply, reply};

impl Daemon {
    pub fn digest_list(&self, _request: &Request) -> Outcome<Reply> {
        reply(200, self.digests.list()?)
    }

    pub fn digest_get(&self, request: &Request) -> Outcome<Reply> {
        reply(200, self.digests.get(&request.unquoted(3))?)
    }

    pub fn digest_create(&self, request: &Request) -> Outcome<Reply> {
        let create = NewDigest {
            title: request.text("title"),
            source_kind: request.text("source_kind"),
            source_url: request.text("source_url"),
            file_name: request.text("file_name"),
            text: request.text("text"),
        };
        reply(201, self.digests.create(&create)?)
    }

    pub fn digest_delete(&self, request: &Request) -> Outcome<Reply> {
        reply(200, self.digests.delete(&request.unquoted(3))?)
    }

    pub fn digest_retry(&self, request: &Request) -> Outcome<Reply> {
        reply(200, self.digests.retry(&request.unquoted(3))?)
    }

    /// RR-628: one tool-free provider answer about the digest library or one
    /// digest, as `POST /v1/artifacts/notes/chat` answers about notes.
    pub fn digest_chat(&self, request: &Request) -> Outcome<Reply> {
        match digest_chat::answer(
            self.digests.library(),
            self.digest_chat.as_ref(),
            &request.body,
        ) {
            Ok(result) => reply(200, result),
            Err(error) => match chat::provider_failure(&error) {
                Some((status, body)) => reply(status, body),
                None => Err(error.into()),
            },
        }
    }
}
