package local.personal.phonebridge;

import java.util.ArrayDeque;

final class TransferQueue<T> {
    private final ArrayDeque<T> items = new ArrayDeque<>();
    private boolean paused;

    synchronized void add(T item) {
        items.addLast(item);
    }

    synchronized T poll() {
        return paused ? null : items.pollFirst();
    }

    synchronized void pauseAndRequeue(T item) {
        items.addFirst(item);
        paused = true;
    }

    synchronized void resume() {
        paused = false;
    }

    synchronized void clear() {
        items.clear();
        paused = false;
    }

    synchronized boolean isEmpty() {
        return items.isEmpty();
    }

    synchronized boolean isPaused() {
        return paused;
    }

    synchronized int size() {
        return items.size();
    }
}
