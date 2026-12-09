<?php
/**
 * GET /live.php — how many Plavia devices are playing right now.
 * Same JSON shape as BitChord's /api/stats/live, so the badge and any
 * reader can use it the same way:
 *   {"online": N, "android": N, "pc": 0, "browser": 0, "updatedAt": <ms epoch>}
 */
require __DIR__ . '/common.php';

$data = plavia_stats_prune(plavia_stats_load(), time());
$counts = plavia_stats_counts($data);
$counts['updatedAt'] = (int)round(microtime(true) * 1000);

plavia_stats_json_out($counts);
