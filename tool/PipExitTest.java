package app.lume.veil;

import java.util.ArrayList;
import java.util.List;
import static app.lume.veil.PipExit.State.*;

/** Deterministic Activity callback orders and a virtual main-thread queue. */
public final class PipExitTest implements PipExit.Host {
    private PipExit.State state = TRANSITION;
    private final List<PipExit.State> events = new ArrayList<>();
    private Runnable queued;
    private final PipExit exit = new PipExit(this);

    @Override public PipExit.State snapshot() { return state; }
    @Override public void publish(PipExit.State state) { events.add(state); }
    @Override public void schedule(Runnable check, long delayMs) {
        assert queued == null && delayMs == 1000;
        queued = check;
    }
    @Override public void cancel(Runnable check) {
        assert queued == check;
        queued = null;
    }

    private void tick() {
        Runnable check = queued;
        queued = null;
        check.run();
    }

    private void enter() {
        exit.modeChanged(true);
        exit.modeChanged(true);
        assert queued == null;
        state = TRANSITION;
    }

    private void expect(PipExit.State outcome) {
        assert events.size() == 2 && events.get(0) == VISIBLE && events.get(1) == outcome : events;
        assert queued == null;
        events.clear();
    }

    private void run() {
        // A slow expansion still has its full intent after four checks.
        enter();
        exit.modeChanged(false);
        for (int i = 0; i < 4; i++) tick();
        state = RESUMED;
        exit.resumed();
        exit.modeChanged(false);
        expect(RESUMED);

        enter();
        state = RESUMED;
        exit.resumed();
        exit.modeChanged(false);
        expect(RESUMED);

        for (PipExit.State outcome : new PipExit.State[]{STOPPED, RESUMED}) {
            enter();
            exit.modeChanged(false);
            state = outcome;
            tick(); // query recovers a missing lifecycle callback
            expect(outcome);
        }

        enter();
        exit.modeChanged(false);
        Runnable stale = queued;
        exit.modeChanged(true);
        exit.modeChanged(false);
        stale.run();
        assert events.size() == 1 && queued != null;
        exit.stopped();
        expect(STOPPED);

        // Mode says exit, snapshot still says PiP. No more callbacks.
        for (PipExit.State outcome : new PipExit.State[]{STOPPED, RESUMED}) {
            enter();
            exit.modeChanged(false);
            state = VISIBLE;
            for (int i = 0; i < 12; i++) tick();
            assert queued != null && events.size() == 1;
            state = outcome;
            tick();
            expect(outcome);
        }

        // Only consecutive ambiguous checks count towards the deadline.
        enter();
        exit.modeChanged(false);
        for (int i = 0; i < 4; i++) tick();
        state = VISIBLE;
        tick();
        state = TRANSITION;
        for (int i = 0; i < 4; i++) tick();
        assert queued != null && events.size() == 1;
        tick();
        expect(STOPPED);

        enter();
        exit.modeChanged(false);
        state = VISIBLE;
        tick();
        stale = queued;
        exit.modeChanged(true);
        stale.run();
        assert queued == null && events.size() == 1;
        exit.stopped();
        exit.modeChanged(false);
        expect(STOPPED);

        enter();
        exit.modeChanged(false);
        for (int i = 0; i < 5; i++) {
            assert events.size() == 1;
            exit.modeChanged(false);
            tick();
        }
        state = RESUMED;
        exit.resumed();
        expect(STOPPED);

        enter();
        exit.modeChanged(false);
        stale = queued;
        exit.dispose();
        stale.run();
        assert queued == null && events.size() == 1;
    }

    public static void main(String[] args) {
        new PipExitTest().run();
        System.out.println("PiP lifecycle checks passed");
    }
}
