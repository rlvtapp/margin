//! Starts the relay: reads the configuration, opens the database, loads the APNs key and serves.

use std::net::SocketAddr;
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Duration;

use margin_relay::apns::ApnsSender;
use margin_relay::config::Config;
use margin_relay::routes::{router, system_clock, AppState, RateLimiter};
use margin_relay::store::Store;
use tokio::sync::Notify;
use tracing_subscriber::EnvFilter;

/// Devices with no activity for 90 days are pruned to keep storage bounded.
const STALE_DEVICE_AGE_MS: i64 = 90 * 24 * 60 * 60 * 1000;

/// How often stale-device cleanup runs in the background.
const PRUNE_INTERVAL: Duration = Duration::from_secs(6 * 60 * 60);

/// Maximum time to wait for in-flight HTTP requests to drain during graceful shutdown.
const SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(15);

#[tokio::main]
async fn main() -> ExitCode {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();

    match run().await {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("margin-relay: {message}");
            ExitCode::FAILURE
        }
    }
}

async fn prune_once(store: &Arc<Store>, now_ms: i64) {
    let cutoff = now_ms.saturating_sub(STALE_DEVICE_AGE_MS);
    let store = Arc::clone(store);
    match tokio::task::spawn_blocking(move || store.prune_stale_devices(cutoff)).await {
        Ok(Ok(pruned)) if pruned > 0 => {
            tracing::info!(pruned, "pruned stale devices");
        }
        Ok(Ok(_)) => {}
        Ok(Err(error)) => {
            tracing::warn!(%error, "stale device pruning failed");
        }
        Err(error) => {
            tracing::warn!(%error, "stale device pruning task panicked");
        }
    }
}

async fn run() -> Result<(), String> {
    let config = Config::from_env()?;

    let key = config.apns_key.read()?;
    let sender = ApnsSender::new(&key, &config.apns_key_id, &config.apns_team_id)?;

    let store = Arc::new(
        Store::open(&config.database_path)
            .map_err(|e| format!("could not open DATABASE_PATH: {e}"))?,
    );
    let clock = system_clock();

    prune_once(&store, clock()).await;

    let state = AppState {
        store: Arc::clone(&store),
        sender: Arc::new(sender),
        public_url: config.public_url.clone(),
        gmail_push_token: config.gmail_push_token.clone(),
        allowed_topics: config.allowed_topics.clone(),
        rate_limiter: Arc::new(RateLimiter::default()),
        clock: Arc::clone(&clock),
    };

    let listener = tokio::net::TcpListener::bind(("0.0.0.0", config.port))
        .await
        .map_err(|e| format!("could not listen on port {}: {e}", config.port))?;
    tracing::info!(port = config.port, "margin relay listening");

    let shutdown_notify = Arc::new(Notify::new());

    // Periodically prune stale devices in the background until shutdown.
    let prune_store = Arc::clone(&store);
    let prune_clock = Arc::clone(&clock);
    let prune_shutdown = Arc::clone(&shutdown_notify);
    let prune_task = tokio::spawn(async move {
        let mut interval = tokio::time::interval(PRUNE_INTERVAL);
        interval.tick().await; // skip immediate tick; we already pruned at startup
        loop {
            tokio::select! {
                _ = interval.tick() => prune_once(&prune_store, prune_clock()).await,
                _ = prune_shutdown.notified() => break,
            }
        }
    });

    let server_shutdown = Arc::clone(&shutdown_notify);
    let app = router(state).into_make_service_with_connect_info::<SocketAddr>();
    let mut server = tokio::spawn(async move {
        axum::serve(listener, app)
            .with_graceful_shutdown(async move { server_shutdown.notified().await })
            .await
    });

    let result = tokio::select! {
        res = &mut server => {
            shutdown_notify.notify_waiters();
            res.map_err(|e| format!("server task error: {e}"))?
                .map_err(|e| format!("server error: {e}"))
        }
        _ = shutdown_signal() => {
            tracing::info!("shutdown signal received, draining in-flight requests");
            shutdown_notify.notify_waiters();
            match tokio::time::timeout(SHUTDOWN_TIMEOUT, &mut server).await {
                Ok(res) => res
                    .map_err(|e| format!("server task error: {e}"))?
                    .map_err(|e| format!("server error: {e}")),
                Err(_) => {
                    tracing::warn!(
                        timeout_secs = SHUTDOWN_TIMEOUT.as_secs(),
                        "graceful shutdown timed out; exiting"
                    );
                    server.abort();
                    Ok(())
                }
            }
        }
    };

    prune_task.abort();
    result
}

/// Resolves on Ctrl-C or SIGTERM so in-flight requests can finish.
async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut signal) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            signal.recv().await;
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();
    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
}
