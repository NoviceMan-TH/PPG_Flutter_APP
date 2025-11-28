// ✅ main.dart 
import 'package:flutter/material.dart';
import 'scan_page.dart';
import 'data_page.dart';
import 'settings_page.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:convert';      // utf8.encode 를 위해 필요
import 'package:shared_preferences/shared_preferences.dart';
import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized(); // 비동기 초기화 위해 필수
  FlutterForegroundTask.init(               // 백그라운드 작업 알림 초기화
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'ble_channel',
      channelName: 'BLE 수신',
      channelDescription: 'BLE 데이터를 수신합니다.',
      channelImportance: NotificationChannelImportance.LOW,
      priority: NotificationPriority.LOW,
    ),
    iosNotificationOptions: const IOSNotificationOptions(),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.repeat(1000),
    ),
  );
  runApp(const MaterialApp(home: BleApp()));    // 앱 실행, BleApp이 메인 위젯
}

class BleApp extends StatefulWidget {
  const BleApp({super.key});
  @override
  State<BleApp> createState() => _BleAppState();
}

class _BleAppState extends State<BleApp> {
  int _selectedIndex = 0;

  final int bufferLength = 700;
  List<double?> circularBuffer = List.filled(700, null);
  int writeIndex = 0;
  int latestBpm = 0;
  List<int> receivedLog = [];

  DateTime? startTime; // ✅ 추가: MCU timestamp 기준 시작 시간
  int sampleIndex = 0; // ✅ 전역 sampleIndex

  BluetoothDevice? connectedDevice;
  BluetoothCharacteristic? notifyChar;
  BluetoothCharacteristic? ppgChar;
  BluetoothCharacteristic? bpmChar;
  BluetoothCharacteristic? commandChar;
  bool autoClearDataOnDisconnect = false;
  bool autoSaveEnabled = false;

  Timer? autoSaveTimer;
  List<double> ppgHistory = [];
  List<DateTime> ppgTimestamps = [];
  List<int> bpmHistory = [];

  int autoSaveIntervalMinutes = 5;
  int autoSaveDurationSeconds = 30; // ✅ 추가

  @override
  void initState() {
    super.initState();
    requestManageAllFilesPermission();
    startAutoSaveTimer();
    startForegroundService();
  }

  @override
  void dispose() {
    _commandCharSubscription?.cancel(); // ✅ commandChar listener 해제
    autoSaveTimer?.cancel();            // ✅ 자동 저장 타이머 해제
    super.dispose();
  }
  Future<void> startForegroundService() async {
    final isRunning = await FlutterForegroundTask.isRunningService;
    if (!isRunning) {
      await FlutterForegroundTask.startService(
        notificationTitle: 'BLE 연결 유지 중',
        notificationText: '앱이 백그라운드에서도 BLE 데이터를 수신합니다.',
      );
    }
  }

  void setAutoSaveInterval(int value) {
    setState(() {
      autoSaveIntervalMinutes = value;
      startAutoSaveTimer();
    });
  }

  void setAutoSaveDuration(int value) { 
    setState(() {
      autoSaveDurationSeconds = value;
    });
  }

  void startAutoSaveTimer() {
    autoSaveTimer?.cancel();
    autoSaveTimer = Timer.periodic(Duration(minutes: autoSaveIntervalMinutes), (_) {
      if (autoSaveEnabled && ppgHistory.isNotEmpty) {
        //setStartTime(DateTime.now());
        //resetSampleIndex();
        debugPrint("🕒 startTime 갱신됨: ${startTime.toString()}");
        //saveDataToTxtFile(isAuto: true);
      }
    });
  }

  void addReceivedData(int data) {
    setState(() {
      circularBuffer[sampleIndex % bufferLength] = data.toDouble();
      //final timestamp = startTime!.add(Duration(milliseconds: sampleIndex * 4));
      //ppgHistory.add(data.toDouble());
      //ppgTimestamps.add(timestamp);
    // writeIndex 제거, sampleIndex에 의존
    });
    receivedLog.add(data);
    if (receivedLog.length > 500) {
      receivedLog.removeRange(0, receivedLog.length - 500);
    }
  }
  void addBpm(int bpm) {
    setState(() {
      latestBpm = bpm;
      bpmHistory.add(bpm);
    });
  }

  void setConnectedDevice(BluetoothDevice device, BluetoothCharacteristic ppg , BluetoothCharacteristic command /*, BluetoothCharacteristic bpm*/) {
    setState(() {
      connectedDevice = device;
      ppgChar = ppg;
      commandChar = command;
      //bpmChar = bpm;
      //startTime = DateTime.now(); // ✅ BLE 연결된 순간을 시작 시각으로 기록
    });
    listenToCommandChar();
  }

  void setStartTime(DateTime? t) {
  setState(() {
    startTime = t;
    if (t != null) {
      sampleIndex = 0; // null이 아닌 경우에만 초기화
    }
  });
  }

void incrementSampleIndex() {
    setState(() {
      sampleIndex++;
    });
  }

StreamSubscription<List<int>>? _commandCharSubscription;

  void listenToCommandChar() {      // MCU에서 전송이 끝나면 전송이 끝난걸 받아오는 코드입니다. 
  if (commandChar != null) {
    _commandCharSubscription?.cancel();  // ✅ 기존 listener 제거
    _commandCharSubscription  = commandChar!.onValueReceived.listen((value) {
      final msg = utf8.decode(value);
      debugPrint("📩 MCU 메시지 수신됨: $msg");

      if (msg.trim() == "done") {
        debugPrint("📩 MCU 전송 완료 수신됨");
        if (autoSaveEnabled && ppgHistory.isNotEmpty) {
          saveDataToTxtFile(isAuto: true);      // 전송이 끝나면 저장
        } else {
          debugPrint("❗자동저장 비활성화 or 데이터 없음");
        }
      }
    });

    commandChar!.setNotifyValue(true);
    debugPrint("🛎️ commandChar notify 활성화됨");
  }
}

void resetSampleIndex() {
  setState(() {
    sampleIndex = 0;
  });
}



  Future<void> disconnectDevice() async {
    if (connectedDevice != null) {
      await ppgChar?.setNotifyValue(false);
      await bpmChar?.setNotifyValue(false);
      await connectedDevice!.disconnect();
      setState(() {
        connectedDevice = null;
        notifyChar = null;
        ppgChar = null; // ✅ 추가
        bpmChar = null; // ✅ 추가
        if (autoClearDataOnDisconnect) {
          circularBuffer = List.filled(bufferLength, null);
          writeIndex = 0;
          receivedLog.clear();
          ppgHistory.clear();
          ppgTimestamps.clear();
          bpmHistory.clear();
        }
      });
    }
  }

  Future<void> requestManageAllFilesPermission() async {
    if (Platform.isAndroid) {
      const intent = AndroidIntent(
        action: 'android.settings.MANAGE_ALL_FILES_ACCESS_PERMISSION',
      );
      await intent.launch();
    }
  }

  void setAutoClear(bool value) {
    setState(() {
      autoClearDataOnDisconnect = value;
    });
  }

  void clearReceivedData() {
    setState(() {
      circularBuffer = List.filled(bufferLength, null);
      writeIndex = 0;
      receivedLog.clear();
      ppgHistory.clear();
      ppgTimestamps.clear();
      bpmHistory.clear();
      latestBpm = 0;
    });
  }

Future<void> setAutoSaveEnabled(bool value) async {
    setState(() {
      autoSaveEnabled = value;
    });
    
  if (value && commandChar != null) {
    final interval = autoSaveIntervalMinutes * 60 * 1000;  // 분 → 밀리초
    final duration = autoSaveDurationSeconds * 1000;       // 초 → 밀리초

    final command = "start:$interval:$duration";
    await commandChar!.write(
      utf8.encode(command),
      withoutResponse: true,
    );
    debugPrint("📤 MCU에 전송된 명령: $command");
  }

  if (!value && commandChar != null) {
    await commandChar!.write(utf8.encode("stop"), withoutResponse: true);
    debugPrint("🛑 MCU에 stop 명령 전송됨");
  }
  }

  Future<void> selectAutoSaveDirectory() async {
    String? path = await FilePicker.platform.getDirectoryPath(dialogTitle: '자동 저장 폴더 선택');
    if (path != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('auto_save_path', path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('✅ 자동 저장 폴더 설정됨: $path')),
      );
    }
  }

Future<void> saveDataToTxtFile({bool isAuto = false}) async {
  try {
    final now = DateTime.now();
    final List<double> savePpg;
    final List<DateTime> saveTimestamps;

    if (isAuto) {
      //setStartTime(now);  // startTime을 현재 시각으로 갱신
      //final cutoff = now.subtract(Duration(milliseconds: autoSaveDurationSeconds * 1000));
      final sampleCount = (autoSaveDurationSeconds * 1000) ~/ 4; // 4ms 간격 기준 샘플 수
      final startIndex = ppgTimestamps.length > sampleCount ? ppgTimestamps.length - sampleCount : 0;
      savePpg = ppgHistory.sublist(startIndex);
      saveTimestamps = ppgTimestamps.sublist(startIndex);
    } else {
      savePpg = List.from(ppgHistory);
      saveTimestamps = List.from(ppgTimestamps);
    }
    final timestamp = now.toIso8601String().replaceAll(':', '-');
    final defaultFileName = 'ppg_data_$timestamp.txt';

    final avgBpm = bpmHistory.isNotEmpty ? bpmHistory.reduce((a, b) => a + b) / bpmHistory.length : 0;

    final buffer = StringBuffer();
    buffer.writeln('📄 PPG 데이터 저장 (시간: $timestamp)');
    buffer.writeln('평균 BPM: ${avgBpm.toStringAsFixed(2)}');
    buffer.writeln('PPG 값 (${savePpg.length}개):');
    buffer.writeln('time , value');

  for (int i = 0; i < savePpg.length; i++) {
    buffer.writeln('${saveTimestamps[i].toIso8601String()} , ${savePpg[i].toStringAsFixed(2)}');
  }
 

    final contentBytes = Uint8List.fromList(utf8.encode('\uFEFF${buffer.toString()}'));

    if (isAuto) {
      final prefs = await SharedPreferences.getInstance();
      final autoSaveDir = prefs.getString('auto_save_path');
      if (autoSaveDir == null) return;
      final file = File('$autoSaveDir/$defaultFileName');
      await file.writeAsBytes(contentBytes);
    } else {
      await FilePicker.platform.saveFile(
        dialogTitle: '저장 위치를 선택하세요',
        fileName: defaultFileName,
        type: FileType.custom,
        allowedExtensions: ['txt'],
        bytes: contentBytes,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('TXT 저장 완료')),
      );
    }

    if (isAuto) return;
    ppgHistory.clear();
    ppgTimestamps.clear();
    bpmHistory.clear();
  } catch (e) {
    debugPrint('파일 저장 실패: $e');
  }
}
  @override
  Widget build(BuildContext context) {
    final pages = [
      ScanPage(
        onDeviceConnected: setConnectedDevice,
        onDataReceived: addReceivedData,
        onBpmReceived: addBpm,
        onDisconnect: disconnectDevice,
        connectedDevice: connectedDevice,
      ),
      DataPage(
        circularBuffer: circularBuffer,
        latestBpm: latestBpm,
        receivedLog: receivedLog,
        ppgChar: ppgChar,
        bpmChar: bpmChar,
        commandChar: commandChar,
        notifyChar: notifyChar,  // ✅ 추가
        onDataReceived: addReceivedData,
        onBpmReceived: addBpm,
        onTimestampReceived: (int ppg, DateTime? t) {                                                                                                               
          setState(() {
            //debugPrint('Adding PPG: $ppg at timestamp: $t');
            ppgHistory.add(ppg.toDouble());
            ppgTimestamps.add(t ?? DateTime.now()); // null이면 현재 시간으로 대체
         });
        },
        startTime: startTime,
        
        onSetStartTime: setStartTime, // ✅ 추가
        sampleIndex: sampleIndex, // ✅ 전달
        onIncrementSampleIndex: incrementSampleIndex, // ✅ 전달
        onResetSampleIndex: resetSampleIndex, // ✅ 추가
      ),
      SettingsPage(
        isConnected: connectedDevice != null,
        onDisconnect: disconnectDevice,
        autoClearDataOnDisconnect: autoClearDataOnDisconnect,
        onAutoClearChanged: setAutoClear,
        onClearDataPressed: clearReceivedData,
        autoSaveEnabled: autoSaveEnabled,
        onAutoSaveChanged: setAutoSaveEnabled,
        onManualSavePressed: saveDataToTxtFile,
        autoSaveIntervalMinutes: autoSaveIntervalMinutes,
        onAutoSaveIntervalChanged: setAutoSaveInterval,
        receivedLog: receivedLog,
        onSelectAutoSaveDirectory: selectAutoSaveDirectory,
        autoSaveDurationSeconds: autoSaveDurationSeconds,
        onAutoSaveDurationChanged: setAutoSaveDuration,
      ),
    ];

    return Scaffold(
       body: IndexedStack( // ✅ 페이지 상태 유지
        index: _selectedIndex,
        children: pages,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (index) => setState(() => _selectedIndex = index),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.search), label: '스캔'),
          BottomNavigationBarItem(icon: Icon(Icons.data_usage), label: '데이터'),
          BottomNavigationBarItem(icon: Icon(Icons.settings), label: '설정'),
        ],
      ),
    );
  }
}
