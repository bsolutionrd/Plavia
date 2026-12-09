<?php
/**
 * Plavia live stats — shared helpers.
 *
 * What is stored: ONLY anonymous playback heartbeats:
 *   { random device id, platform (android|pc|browser), app version, last-seen timestamp }
 * No IP addresses, no accounts, no e-mails, no track or song data.
 * Entries expire 90 seconds after the last heartbeat, so the count is
 * "devices playing right now", not a user list.
 */

define('PLAVIA_STATS_TTL', 90); // seconds a device counts as "listening" after its last heartbeat
define('PLAVIA_STATS_DIR', __DIR__ . '/data');
define('PLAVIA_STATS_FILE', PLAVIA_STATS_DIR . '/heartbeats.json');

function plavia_stats_load() {
    if (!is_file(PLAVIA_STATS_FILE)) return [];
    $raw = @file_get_contents(PLAVIA_STATS_FILE);
    if ($raw === false || $raw === '') return [];
    $data = json_decode($raw, true);
    return is_array($data) ? $data : [];
}

function plavia_stats_prune(array $data, $now) {
    $out = [];
    foreach ($data as $id => $e) {
        if (!is_array($e) || !isset($e['t'])) continue;
        if ($now - (int)$e['t'] <= PLAVIA_STATS_TTL) $out[$id] = $e;
    }
    return $out;
}

function plavia_stats_save(array $data) {
    if (!is_dir(PLAVIA_STATS_DIR)) {
        @mkdir(PLAVIA_STATS_DIR, 0755, true);
    }
    // Atomic rename: readers never see a half-written file.
    $tmp = PLAVIA_STATS_FILE . '.tmp.' . getmypid();
    if (@file_put_contents($tmp, json_encode($data), LOCK_EX) === false) return false;
    return @rename($tmp, PLAVIA_STATS_FILE);
}

function plavia_stats_counts(array $data) {
    $c = ['online' => 0, 'android' => 0, 'pc' => 0, 'browser' => 0];
    foreach ($data as $e) {
        $c['online']++;
        $p = isset($e['p']) ? $e['p'] : 'android';
        if (isset($c[$p])) $c[$p]++;
    }
    return $c;
}

/** Exclusive lock for a read-modify-write cycle. Returns the lock handle or null. */
function plavia_stats_lock() {
    if (!is_dir(PLAVIA_STATS_DIR)) {
        @mkdir(PLAVIA_STATS_DIR, 0755, true);
    }
    $fp = @fopen(PLAVIA_STATS_DIR . '/.lock', 'c');
    if ($fp === false) return null;
    if (!flock($fp, LOCK_EX)) {
        fclose($fp);
        return null;
    }
    return $fp;
}

function plavia_stats_unlock($fp, array $data) {
    plavia_stats_save($data);
    flock($fp, LOCK_UN);
    fclose($fp);
}

function plavia_stats_json_out(array $payload) {
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store, max-age=0');
    echo json_encode($payload);
    exit;
}
