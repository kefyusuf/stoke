use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::{SystemTime, UNIX_EPOCH};

use tiny_http::{Header, Method, Response, Server};

fn resolve_port() -> u16 {
    match std::env::var("PORT") {
        Ok(raw) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return 3000;
            }
            let port: u16 = trimmed
                .parse()
                .expect("invalid PORT: must be an integer 1..65535");
            assert!(
                (1..=65535).contains(&port),
                "invalid PORT: must be an integer 1..65535"
            );
            port
        }
        Err(_) => 3000,
    }
}

fn json_response(status: u16, body: String) -> Response<std::io::Cursor<Vec<u8>>> {
    let content_type: Header = "Content-Type: application/json"
        .parse()
        .expect("valid header");
    let nosniff: Header = "X-Content-Type-Options: nosniff"
        .parse()
        .expect("valid header");
    Response::from_string(body)
        .with_status_code(status)
        .with_header(content_type)
        .with_header(nosniff)
}

fn main() {
    let port = resolve_port();
    let server = Arc::new(Server::http(("0.0.0.0", port)).expect("failed to bind"));
    let running = Arc::new(AtomicBool::new(true));

    let srv_sig = Arc::clone(&server);
    let run_sig = Arc::clone(&running);
    ctrlc::set_handler(move || {
        run_sig.store(false, Ordering::SeqCst);
        srv_sig.unblock();
    })
    .expect("failed to set signal handler");

    println!("kit-sample-rs listening on :{port}");
    while running.load(Ordering::SeqCst) {
        let request = match server.recv() {
            Ok(req) => req,
            Err(_) => break,
        };
        let path = request.url().split('?').next().unwrap_or("/");
        let resp = match (request.method(), path) {
            (&Method::Get, "/") => {
                let secs = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                json_response(
                    200,
                    format!("{{\"ok\":true,\"stack\":\"rust\",\"epoch\":{secs}}}\n"),
                )
            }
            (&Method::Get, "/healthz") => json_response(200, "{\"ok\":true}\n".to_string()),
            _ => json_response(404, "{\"ok\":false,\"error\":\"not found\"}\n".to_string()),
        };
        let _ = request.respond(resp);
    }
    println!("kit-sample-rs shut down cleanly.");
}
