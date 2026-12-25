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

$apkUrl = 'https://jadwal.id-giti.com/staff/download/LoewixSales-v1.9.15.apk?v=' . time();

$msg = 'Pembaruan v1.9.15: Sinkronisasi otomatis absensi kunjungan lapangan & indikator peringatan jam pulang kantor.';

$response = [
    'status'         => 'success',
    'latest_version' => '1.9.15',
    'min_version'    => '1.9.15',
    'version'        => '1.9.15',
    'version_code'   => 250,
    'force_update'   => true,
    'update_url'     => $apkUrl,
    'download_url'   => $apkUrl,
    'update_message' => $msg,
    'force_message'  => $msg,
    'changelog'      => $msg,
    'data' => [
        'latest_version' => '1.9.15',
        'min_version'    => '1.9.15',
        'version'        => '1.9.15',
        'version_code'   => 250,
        'force_update'   => true,
        'update_url'     => $apkUrl,
        'download_url'   => $apkUrl,
        'update_message' => $msg,
        'force_message'  => $msg,
        'changelog'      => $msg,
    ]
];

echo json_encode($response);
