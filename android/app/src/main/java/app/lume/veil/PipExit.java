package app.lume.veil;

/** Main-thread owner of a PiP session. Mode exit alone cannot distinguish
 * expansion from dismissal. Keep the original playback intent until settled. */
final class PipExit {
    enum State { VISIBLE, RESUMED, STOPPED, TRANSITION }
    interface Host {
        State snapshot();
        void publish(State state);
        void schedule(Runnable check, long delayMs);
        void cancel(Runnable check);
    }

    private final Host host;
    private boolean active;
    private Runnable pending;
    private static final int CHECKS = 5;

    PipExit(Host host) { this.host = host; }

    void modeChanged(boolean visible) {
        if (visible) {
            cancelCheck();
            if (active) return;
            active = true;
            host.publish(State.VISIBLE);
        } else if (active && pending == null) {
            State state = host.snapshot();
            if (state == State.RESUMED || state == State.STOPPED) finish(state);
            else checkLater(CHECKS);
        }
    }

    void resumed() {
        if (active && host.snapshot() == State.RESUMED) finish(State.RESUMED);
    }

    void stopped() {
        if (active) finish(State.STOPPED);
    }

    private void checkLater(int remaining) {
        pending = new Runnable() {
            @Override public void run() {
                if (pending != this) return;
                pending = null;
                State state = host.snapshot();
                // A stale visible snapshot after an exit is not a new mode
                // callback. Keep one check alive until the signals agree.
                if (state == State.VISIBLE) {
                    checkLater(CHECKS);
                    return;
                }
                if (state == State.TRANSITION && remaining > 1) {
                    checkLater(remaining - 1);
                    return;
                }
                finish(state == State.RESUMED ? State.RESUMED : State.STOPPED);
            }
        };
        host.schedule(pending, 1000);
    }

    private void cancelCheck() {
        if (pending != null) host.cancel(pending);
        pending = null;
    }

    void dispose() {
        cancelCheck();
        active = false;
    }

    private void finish(State state) {
        dispose();
        host.publish(state);
    }
}
