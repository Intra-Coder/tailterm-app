package tech.intrador.tailterm.remote

import java.net.Socket
import java.net.SocketAddress
import kotlinx.coroutines.suspendCancellableCoroutine

/** Closes [socket], ignoring any exception from a socket that is already unusable. */
fun closeQuietly(socket: Socket) {
    try {
        socket.close()
    } catch (_: Exception) {
        // Closing is best effort and must not mask the outcome that caused it.
    }
}

/**
 * Connects [socket] to [endpoint] on a daemon worker thread. Cancelling the caller closes [socket]
 * from the cancellation handler, so teardown does not wait for a blocking connect to return; the
 * worker's late outcome is ignored once the continuation has been cancelled.
 */
suspend fun connectSocket(socket: Socket, endpoint: SocketAddress, timeoutMillis: Int) {
    suspendCancellableCoroutine<Unit> { continuation ->
        continuation.invokeOnCancellation { closeQuietly(socket) }
        val worker = Thread({
            val outcome = try {
                socket.connect(endpoint, timeoutMillis)
                Result.success(Unit)
            } catch (failure: Throwable) {
                Result.failure(failure)
            }
            try {
                continuation.resumeWith(outcome)
            } catch (_: IllegalStateException) {
                // The caller cancelled and closed the socket while connect was still blocked.
            }
        }, "tailterm-vnc-connect")
        worker.isDaemon = true
        worker.start()
    }
}
