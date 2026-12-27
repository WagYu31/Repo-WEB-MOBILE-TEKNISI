<?php
/**
 * API Sales Version Check
 * Returns the latest and minimum required app version.
 * To force update: set min_version equal to latest_version.
 */
header('Content-Type: application/json');
header('Access-Control-Allow-Origin: *');
header('Access-Control-Allow-Methods: GET');
header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');
header('Pragma: no-cache');

$apkUrl = 'https://jadwal.id-giti.com/staff/download/LoewixSales-v2.2.0.apk?v=' . time();

$msg = 'Pembaruan v2.2.0: Kompas HP real-time (motor ikut arah hadap HP Utara/Timur/Selatan/Barat), motor meluncur halus saat jalan, & Mode Navigasi Turn-by-Turn langsung di dalam aplikasi!';

$response = [
    'status'         => 'success',
    'latest_version' => '2.2.0',
    'min_version'    => '2.2.0',
    'version'        => '2.2.0',
    'version_code'   => 280,
    'force_update'   => true,
    'update_url'     => $apkUrl,
    'download_url'   => $apkUrl,
    'update_message' => $msg,
    'force_message'  => $msg,
    'changelog'      => $msg,
    'data' => [
        'latest_version' => '2.0.0',
        'min_version'    => '2.0.0',
        'version'        => '2.0.0',
        'version_code'   => 260,
        'force_update'   => true,
        'update_url'     => $apkUrl,
        'download_url'   => $apkUrl,
        'update_message' => $msg,
        'force_message'  => $msg,
        'changelog'      => $msg,
    ]
];

echo json_encode($response);
