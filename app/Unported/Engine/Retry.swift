// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Run an async throwing operation, retrying transient network failures with
/// exponential backoff (policy + classification live in RetryPolicy, which is
/// unit tested). Non-retryable errors (404, bad URL, cancellation) propagate
/// immediately so we fail fast instead of hammering a dead endpoint.
func withRetry<T>(
    maxRetries: Int = RetryPolicy.maxRetries,
    _ operation: @Sendable () async throws -> T
) async throws -> T {
    var attempt = 0
    while true {
        do {
            return try await operation()
        } catch {
            // Stop if we're out of budget or the error isn't a transient network one.
            let retryable: Bool
            if let urlError = error as? URLError {
                retryable = RetryPolicy.isRetryable(urlErrorCode: urlError.code)
            } else {
                retryable = false
            }
            guard retryable, attempt < maxRetries, !Task.isCancelled else { throw error }
            let delay = RetryPolicy.backoffDelay(attempt: attempt)
            try? await Task.sleep(for: .seconds(delay))
            attempt += 1
        }
    }
}
