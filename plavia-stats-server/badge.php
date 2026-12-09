<?php
/**
 * GET /badge.php — "LISTENING NOW" badge, shields.io for-the-badge style.
 * Same look as the other README badges (height 28, label #0d1117,
 * Plavia red #FA2D48 value). Refreshes every 60 s (Cache-Control).
 */
require __DIR__ . '/common.php';

$data = plavia_stats_prune(plavia_stats_load(), time());
$counts = plavia_stats_counts($data);
$n = (string)$counts['online'];

$label = 'LISTENING NOW';
// Verdana 11px, for-the-badge: ~7.7 px per char + 10 px padding each side.
$labelW = (int)ceil(strlen($label) * 7.7 + 20);
$valueW = (int)ceil(strlen($n) * 7.7 + 20);
$w = $labelW + $valueW;

$labelX = (int)round($labelW * 5);            // center of label section, x10 coords
$valueX = (int)round(($labelW + $valueW / 2) * 10);
$labelLen = ($labelW - 20) * 10;              // textLength forces an exact fit
$valueLen = ($valueW - 20) * 10;

header('Content-Type: image/svg+xml; charset=utf-8');
header('Cache-Control: public, max-age=60');

echo '<svg xmlns="http://www.w3.org/2000/svg" width="' . $w . '" height="28" role="img" aria-label="LISTENING NOW: ' . htmlspecialchars($n, ENT_QUOTES) . '">';
echo '<title>LISTENING NOW: ' . htmlspecialchars($n, ENT_QUOTES) . '</title>';
echo '<linearGradient id="s" x2="0" y2="100%"><stop offset="0" stop-color="#bbb" stop-opacity=".1"/><stop offset="1" stop-opacity=".1"/></linearGradient>';
echo '<clipPath id="r"><rect width="' . $w . '" height="28" rx="4" fill="#fff"/></clipPath>';
echo '<g clip-path="url(#r)">';
echo '<rect width="' . $labelW . '" height="28" fill="#0d1117"/>';
echo '<rect x="' . $labelW . '" width="' . $valueW . '" height="28" fill="#FA2D48"/>';
echo '<rect width="' . $w . '" height="28" fill="url(#s)"/>';
echo '</g>';
echo '<g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" text-rendering="geometricPrecision" font-size="110">';
echo '<text transform="scale(.1)" x="' . $labelX . '" y="175" textLength="' . $labelLen . '">' . $label . '</text>';
echo '<text transform="scale(.1)" x="' . $valueX . '" y="175" textLength="' . $valueLen . '" font-weight="bold">' . $n . '</text>';
echo '</g></svg>';
