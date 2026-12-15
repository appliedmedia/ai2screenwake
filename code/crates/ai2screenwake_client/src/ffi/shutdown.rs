// shutdown.rs Copyright (c) 2026:AndrewC. All Rights Reserved. Do Not Distribute.
//! Private foreign-delivery lifetime gate, shared with the executable UI requirements.

use super::{NativeIntent, NativeObserver};
use ai2screenwake_backend::contract::{Empty, Error, Fault, Log, Registry, Ui};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU8, AtomicU64, Ordering},
        mpsc::{Receiver, SyncSender, TrySendError},
    },
    time::Duration,
};

#[derive(Default)]
pub(super) struct Signals {
    pub disposed: AtomicBool,
    pub overflow: AtomicBool,
    pub cleaning: AtomicBool,
    pub cleanup_failed: AtomicBool,
    info_completion: AtomicU8,
    setup_completion: AtomicU64,
    setup_closed: AtomicU64,
}

/// Preserve one completed native effect when ordinary input backpressure fills the queue.
pub(super) fn enqueue(
    commands: &SyncSender<NativeIntent>,
    signals: &Signals,
    intent: NativeIntent,
) -> Result<(), ()> {
    match commands.try_send(intent) {
        Ok(()) => Ok(()),
        Err(TrySendError::Full(intent)) => {
            signals.overflow.store(true, Ordering::Release);
            let completion = match intent {
                NativeIntent::InfoOpened => 1,
                NativeIntent::InfoFailed => 2,
                _ => 0,
            };
            if completion != 0 {
                // One actual browser effect is outstanding; preserve its first completion.
                let _ = signals.info_completion.compare_exchange(
                    0,
                    completion,
                    Ordering::AcqRel,
                    Ordering::Acquire,
                );
            }
            match intent {
                NativeIntent::SetupOpened { session, opened } => {
                    let value = (session << 2) | if opened { 1 } else { 2 };
                    let _ = signals.setup_completion.fetch_update(
                        Ordering::AcqRel,
                        Ordering::Acquire,
                        |previous| (previous >> 2 < session).then_some(value),
                    );
                }
                NativeIntent::CloseSetup { session } => {
                    signals.setup_closed.fetch_max(session, Ordering::AcqRel);
                }
                _ => {}
            }
            Ok(())
        }
        Err(TrySendError::Disconnected(_)) => Err(()),
    }
}

/// Publish overflow before recovering completion through the ordinary logged Actions path.
pub(super) fn drain_inputs(signals: &Signals, bus: &Registry) {
    let session = signals.setup_closed.swap(0, Ordering::AcqRel);
    if session != 0 {
        bus.emit::<Ui::Accessibility::Setup::Dismissed>(Ui::SetupSession { session });
    }
    if signals.overflow.swap(false, Ordering::AcqRel) {
        bus.emit::<Error::Dispatch::Validation::Occurred>(Fault::new(
            "ui_input_overflow",
            "Native inputs arrived faster than they could be handled.",
            true,
        ));
    }
    let completed = signals.info_completion.swap(0, Ordering::AcqRel);
    if completed != 0 {
        bus.emit::<Ui::Info::Website::Completed>(Ui::WebsiteCompletion {
            opened: completed == 1,
        });
    }
    let completed = signals.setup_completion.swap(0, Ordering::AcqRel);
    if completed != 0 {
        bus.emit::<Ui::Accessibility::Setup::Completed>(Ui::SetupCompletion {
            session: completed >> 2,
            opened: completed & 3 == 1,
        });
    }
}

pub(super) fn observe_cleanup(bus: &Registry, signals: Arc<Signals>) {
    bus.observe_action::<Error::Ipc::Protocol::Occurred>(move |failure, _| {
        if signals.cleaning.load(Ordering::Acquire)
            && matches!(
                failure.fault_code.as_str(),
                "socket_cleanup" | "socket_changed"
            )
        {
            signals.cleanup_failed.store(true, Ordering::Release);
        }
    });
}

pub(super) fn deliver_after_disposal(
    disposal: Receiver<()>,
    commands: Receiver<NativeIntent>,
    diagnostics: Registry,
    observer: Arc<dyn NativeObserver>,
    signals: Arc<Signals>,
    packet: Ui::Projection,
) {
    let mut complete = false;
    loop {
        if !complete {
            complete = disposal.recv_timeout(Duration::from_secs(2)).is_ok();
        }
        if complete {
            signals.cleaning.store(false, Ordering::Release);
        }
        if complete && !signals.cleanup_failed.load(Ordering::Acquire) {
            observer.observed(packet.text, packet.flags);
            return;
        }
        diagnostics.emit::<Error::Ipc::Protocol::Occurred>(Fault::new(
            "ui_shutdown_failed",
            "The closed private owner has not finished disposal. Quit can retry.",
            true,
        ));
        if !shutdown_retry(&commands, &diagnostics) {
            return;
        }
    }
}

pub(super) fn report_log_read_failure(bus: &Registry) {
    bus.emit::<Error::Log::Storage::Occurred>(Fault::new(
        "readable_log_read",
        "The readable log could not be opened or read.",
        true,
    ));
}

pub(super) fn shutdown_retry(commands: &Receiver<NativeIntent>, diagnostics: &Registry) -> bool {
    loop {
        match commands.recv() {
            Ok(NativeIntent::Quit) => return true,
            Ok(NativeIntent::ShowLog) => diagnostics.emit::<Log::Session::History::Query>(Empty {}),
            Ok(NativeIntent::CloseLog) => diagnostics.emit::<Ui::Log::Window::Dismissed>(Empty {}),
            Ok(NativeIntent::LogReadFailed) => report_log_read_failure(diagnostics),
            Ok(_) => diagnostics.emit::<Error::Dispatch::Validation::Occurred>(Fault::new(
                "owner_closing",
                "Only diagnostics and shutdown retry are available.",
                true,
            )),
            Err(_) => return false,
        }
    }
}
// end shutdown.rs
