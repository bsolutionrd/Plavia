<?php
/**
 * POST /heartbeat.php — one anonymous playback heartbeat.
 *
 * JSON body: {"id": "<random device UUID, generated once by the app>",
 *             "platform": "android", "version": "1.12"}
 * The app sends this every 30 s ONLY while music is playing (and only
 * when the "count my live listening" toggle is ON in Settings).
 * Response: {"ok": true, "online": N, "android": N, "pc": 0, "browser": 0}
 */
require __DIR__ . '/common.php';

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    http_response_code(405);
    plavia_stats_json_out(['ok' => false, 'error' => 'method']);
}

$body = json_decode(file_get_contents('php://input'), true);
if (!is_array($body)) $body = [];

$id = isset($body['id']) ? (string)$body['id'] : '';
if (!preg_match('/^[A-Za-z0-9][A-Za-z0-9\-_]{7,63}$/', $id)) {
    http_response_code(400);
    plavia_stats_json_out(['ok' => false, 'error' => 'id']);
}

$platform = isset($body['platform']) ? (string)$body['platform'] : 'android';
if (!in_array($platform, ['android', 'pc', 'browser'], true)) $platform = 'android';

$version = isset($body['version']) ? substr((string)$body['version'], 0, 16) : '';

$fp = plavia_stats_lock();
if ($fp === null) {
    http_response_code(500);
    plavia_stats_json_out(['ok' => false, 'error' => 'lock']);
}

$now = time();
$data = plavia_stats_prune(plavia_stats_load(), $now);
$data[$id] = ['t' => $now, 'p' => $platform, 'v' => $version];
plavia_stats_unlock($fp, $data);

$counts = plavia_stats_counts($data);
plavia_stats_json_out(['ok' => true] + $counts);
