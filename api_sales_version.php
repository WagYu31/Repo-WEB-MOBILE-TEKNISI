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

$apkUrl = 'https://jadwal.id-giti.com/staff/download/LoewixSales-v2.0.0.apk?v=' . time();

$msg = 'Pembaruan v2.0.0: Desain baru Corporate Navy/Biru Royal, Live Tracking GPS otomatis jam kerja (06:00-20:00 WIB), & panduan 1-klik izin Lokasi Sepanjang Waktu.';

$response = [
    'status'         => 'success',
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
