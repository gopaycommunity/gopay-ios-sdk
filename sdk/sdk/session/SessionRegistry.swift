import Foundation

/// Thread-safe registry of live ``PaymentSession`` instances keyed by `payment_id`. Supports
/// concurrent payments. The iOS counterpart of the Android `ConcurrentHashMap<String, PaymentSession>`.
actor SessionRegistry {
    private var sessions: [String: PaymentSession] = [:]
    /// Set by ``retire()``: the SDK has moved to another connection and this registry takes no
    /// more sessions.
    private var retired = false

    /// Registers a session, or throws ``GopaySDKError/Code/authPaymentSessionAlreadyExists`` if one
    /// for the same `payment_id` already exists. Mirrors `ConcurrentHashMap.putIfAbsent`.
    ///
    /// A retired registry throws ``GopaySDKError/Code/authPaymentSessionClosed`` instead: the
    /// session was started over the connection a later ``GopaySDK/initialize(with:)`` replaced,
    /// which closes every session of it.
    ///
    /// A session for the same payment that is closed but not yet dropped, as a `close()` running at
    /// the same time leaves it, gives way: the new one takes its place, and the old one's drop,
    /// which removes only itself, leaves the new one alone. The Android registry does the same.
    func register(_ session: PaymentSession) async throws {
        let id = session.paymentId
        while true {
            guard !retired else { throw Self.replacedConnectionError(paymentId: id) }
            guard let existing = sessions[id] else {
                sessions[id] = session
                return
            }
            guard await existing.isClosed else { throw Self.alreadyExistsError(paymentId: id) }
            // Checked again after the wait: another start may have taken the place meanwhile, or
            // the SDK may have retired this registry for another connection.
            if sessions[id] === existing {
                guard !retired else { throw Self.replacedConnectionError(paymentId: id) }
                sessions[id] = session
                return
            }
        }
    }

    /// Throws ``GopaySDKError/Code/authPaymentSessionAlreadyExists`` when a live session for
    /// `paymentId` is registered, the same error ``register(_:)`` throws. What a start asks before
    /// it exchanges the credentials for a token, so a second start for the payment costs no
    /// request; ``register(_:)`` still decides between two starts that both got past this. A
    /// retired registry says nothing here: the start then ends as one over a replaced connection.
    /// Nor does a session that is closed but not yet dropped, as a `close()` that runs at the same
    /// time leaves it for a moment: a start right after `close()` goes through. Mirrors the
    /// Android check before the token request.
    func ensureNoSession(for paymentId: String) async throws {
        guard !retired, let session = sessions[paymentId], await !session.isClosed else { return }
        throw Self.alreadyExistsError(paymentId: paymentId)
    }

    /// `AUTH_012`, word for word the Android message.
    static func alreadyExistsError(paymentId: String) -> GopaySDKError {
        GopaySDKError(
            .authPaymentSessionAlreadyExists,
            message: "A PaymentSession for \(paymentId) already exists; close it before starting a new one."
        )
    }

    /// Removes a session only if it is the currently-registered one for its `payment_id` — so a
    /// losing concurrent session closing itself never evicts the winner. Mirrors
    /// `ConcurrentHashMap.remove(key, value)`.
    func remove(_ session: PaymentSession) {
        let id = session.paymentId
        if let existing = sessions[id], existing === session {
            sessions[id] = nil
        }
    }

    func get(_ paymentId: String) -> PaymentSession? {
        sessions[paymentId]
    }

    func all() -> [PaymentSession] {
        Array(sessions.values)
    }

    /// `AUTH_013` for a session that finished starting over a connection a later
    /// ``GopaySDK/initialize(with:)`` replaced. Word for word the Android message.
    static func replacedConnectionError(paymentId: String) -> GopaySDKError {
        GopaySDKError(
            .authPaymentSessionClosed,
            message: "PaymentSession for \(paymentId) is closed: initialize switched to another connection while it started."
        )
    }

    /// Takes no more sessions from now on and returns the ones it holds, for the SDK to close.
    /// Called once the SDK has switched to another connection; a session that registers before
    /// this is in the returned list, one that registers after it is refused.
    func retire() -> [PaymentSession] {
        retired = true
        return Array(sessions.values)
    }
}
