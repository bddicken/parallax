//! LinkedIn Live video. LinkedIn's live API is for approved partners only, and
//! each stream gets its own URL and key from LinkedIn's Live Studio page. So
//! the client drives that page (schedule the stream, get the URL and key, go
//! live) and passes the URL and key in with the start request.

use crate::protocol::LinkedinIngest;

/// Where to push: the stream's URL plus its key.
pub fn ingest_url(ingest: Option<&LinkedinIngest>) -> Result<String, String> {
    let Some(ingest) = ingest else {
        return Err("Parallax didn't get a stream URL and key from LinkedIn.".into());
    };
    let (url, key) = (ingest.rtmp_url.trim(), ingest.stream_key.trim());
    if !(url.starts_with("rtmp://") || url.starts_with("rtmps://")) {
        return Err("LinkedIn's stream URL doesn't start with rtmp:// or rtmps://.".into());
    }
    if key.is_empty() {
        return Err("LinkedIn's stream key is empty.".into());
    }
    Ok(format!("{}/{key}", url.trim_end_matches('/')))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ingest(url: &str, key: &str) -> LinkedinIngest {
        LinkedinIngest { rtmp_url: url.into(), stream_key: key.into() }
    }

    #[test]
    fn appends_the_key() {
        let url = ingest_url(Some(&ingest("rtmps://live.example.com:443/live/", " abc "))).unwrap();
        assert_eq!(url, "rtmps://live.example.com:443/live/abc");
        assert_eq!(ingest_url(Some(&ingest("rtmp://live.example.com/live", "abc"))).unwrap(), "rtmp://live.example.com/live/abc");
    }

    #[test]
    fn says_what_is_missing() {
        assert!(ingest_url(None).unwrap_err().contains("didn't get"));
        assert!(ingest_url(Some(&ingest("https://example.com", "abc"))).unwrap_err().contains("rtmp://"));
        assert!(ingest_url(Some(&ingest("rtmps://live.example.com/live", " "))).unwrap_err().contains("key is empty"));
    }
}
