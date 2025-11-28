//scan_page.dart
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
//import 'dart:typed_data';
import 'package:permission_handler/permission_handler.dart';
import 'dart:async';
//import 'dart:convert';

class ScanPage extends StatefulWidget {
  final void Function(BluetoothDevice, BluetoothCharacteristic,BluetoothCharacteristic ) onDeviceConnected;

  final ValueChanged<int> onDataReceived;
  final ValueChanged<int> onBpmReceived;
  final Future<void> Function() onDisconnect;
  final BluetoothDevice? connectedDevice;

  const ScanPage({
    super.key,
    required this.onDeviceConnected,
    required this.onDataReceived,
    required this.onBpmReceived,
    required this.onDisconnect,
    required this.connectedDevice,
  });

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  List<ScanResult> scanResults = [];
  bool isScanning = false;
  StreamSubscription<List<ScanResult>>? _scanSubscription;

  @override
  void initState() {
    super.initState();
    requestPermissions();
  }

  Future<void> requestPermissions() async {
    await [
      Permission.location,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();
  }

  void startScan() {
    if (isScanning) return;
    setState(() {
      scanResults.clear();
      isScanning = true;
    });
    FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
    _scanSubscription = FlutterBluePlus.scanResults.listen((results) {
      setState(() => scanResults = results);
    });
    Future.delayed(const Duration(seconds: 10), stopScan);
  }

  Future<void> stopScan() async {
    if (!isScanning) return;
    await FlutterBluePlus.stopScan();
    await _scanSubscription?.cancel();
    _scanSubscription = null;
    if (mounted) {
      setState(() => isScanning = false);
    }
  }
  //1초에 몇개 받는지 확인하는 전역변수
  int notifyCount = 0;
  int totalPpgCount = 0;
  DateTime lastSecond = DateTime.now();


  void connectToDevice(BluetoothDevice device) async {
    try {
      if (widget.connectedDevice != null) {
        await widget.onDisconnect();
        await Future.delayed(const Duration(milliseconds: 500));
      }

      await stopScan();
      
      // 연결 상태 확인
      if (device.isConnected) {
        debugPrint("✅ 이미 연결된 상태");
      } else {
        debugPrint("🔗 연결 시도 중...");
        await device.connect(timeout: const Duration(seconds: 15));
        debugPrint("✅ 연결 성공!");
      }

      debugPrint("🔍 서비스 검색 중...");
      final services = await device.discoverServices();
      debugPrint("📋 발견된 서비스 수: ${services.length}");
      //await device.requestMtu(247);
      bool isConnectedHandled = false;
      BluetoothCharacteristic? commandChar;
      BluetoothCharacteristic? ppgChar;
      //BluetoothCharacteristic? bpmChar;
      for (var service in services) {
        debugPrint("🔧 서비스 UUID: ${service.uuid}");
        
        for (var char in service.characteristics) {
          final uuid = char.uuid.toString().toLowerCase();
          debugPrint("📡 특성 UUID: $uuid, 속성: ${char.properties}");

          // Command 특성 저장
          /*if (uuid.endsWith("2a99")) {
            commandChar = char;
            debugPrint("💬 Command 특성 발견!");
          }*/

         /// if (char.properties.notify) {
            debugPrint("🔔 Notify 활성화: $uuid");
           // await char.setNotifyValue(true);

            /*char.onValueReceived.listen((value) {
              final now = DateTime.now();
              if (now.difference(lastSecond).inMilliseconds >= 1000) {
                debugPrint("📊 1초 동안 받은 PPG 값 개수: $totalPpgCount");
                lastSecond = now;
                totalPpgCount = 0;
              }

              //debugPrint("📩 데이터 수신: UUID=$uuid, 길이=${value.length}, 값=$value");
              //device.mtu.first.then((mtuValue) {
                //debugPrint("🔧 현재 MTU 크기: $mtuValue");
              //});

              
              try {
                if (uuid.endsWith("2a5b") && value.length >= 2) {
                  final byteData = ByteData.sublistView(Uint8List.fromList(value));

                  for (int i = 0; i < value.length; i += 2) {
                    if (i + 1 >= value.length) break;  // ✅ 안전장치 추가
                    final ppg = byteData.getUint16(i, Endian.little);
                    totalPpgCount++;
                    //debugPrint("📊 PPG 값: $ppg");
                    widget.onDataReceived(ppg);
                  }
                } else if (uuid.endsWith("2a37") && value.length >= 2) {
                  // BPM 데이터
                  final bpm = value[1];
                  debugPrint("💓 BPM 값: $bpm");
                  widget.onBpmReceived(bpm);
                } 
              } catch (e) {
                debugPrint("❌ 데이터 파싱 오류: $e");
              }
            });*/
            if (uuid.endsWith("2a5b")) {
              ppgChar = char;
            }
            if (uuid.endsWith("2a99")) {
              commandChar = char;
            }

            /*if (uuid.endsWith("2a37")) {
               bpmChar = char;
              }*/
            if (!isConnectedHandled && ppgChar != null && commandChar != null /*&& bpmChar != null*/) {
              widget.onDeviceConnected(device, ppgChar,commandChar);
              isConnectedHandled = true;
            }
          //}
        }
      }

      // 연결 후 명령 전송 (선택사항)
     /* if (commandChar != null) {
        debugPrint("📤 Start 명령 전송");
        await commandChar.write(utf8.encode("start"));
      }*/

    } catch (e) {
      debugPrint("🔴 연결 오류: $e");
       if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('연결 실패: $e')),
        );
       }
    }
  }

  @override
  void dispose() {
    _scanSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isConnected = widget.connectedDevice != null;

    return Scaffold(
      appBar: AppBar(title: const Text("🔍 BLE 기기 스캔")),
      body: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              ElevatedButton(
                onPressed: (!isConnected && !isScanning) ? startScan : null,
                child: isScanning
                    ? const Text("스캔 중...")
                    : const Text("스캔 시작"),
              ),
              ElevatedButton(
                onPressed: isConnected ? widget.onDisconnect : null,
                child: const Text("연결 해제"),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (isConnected)
            Padding(
              padding: const EdgeInsets.all(12.0),
              child: Column(
                children: [
                  const Text(
                    "✅ 기기 연결됨",
                    style: TextStyle(color: Colors.green, fontSize: 16),
                  ),
                  Text(
                    "기기: ${widget.connectedDevice?.platformName ?? 'Unknown'}",
                    style: const TextStyle(fontSize: 14),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.builder(
              itemCount: scanResults.length,
              itemBuilder: (context, index) {
                final r = scanResults[index];
                return ListTile(
                  title: Text(
                    r.device.platformName.isNotEmpty
                        ? r.device.platformName
                        : r.device.remoteId.toString(),
                  ),
                  subtitle: Text("RSSI: ${r.rssi}"),
                  trailing: ElevatedButton(
                    onPressed: isConnected ? null : () => connectToDevice(r.device),
                    child: const Text("연결"),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}