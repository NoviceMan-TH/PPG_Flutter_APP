//data_page.dart
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'dart:typed_data';
import 'dart:async';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'dart:convert'; // utf8.encode 를 위해 필요

class DataPage extends StatefulWidget {
  final List<double?> circularBuffer;
  final int latestBpm;
  final List<int> receivedLog;
  final BluetoothCharacteristic? notifyChar;
  final ValueChanged<int> onDataReceived;
  final ValueChanged<int> onBpmReceived;
  final BluetoothCharacteristic? ppgChar;
  final BluetoothCharacteristic? bpmChar;
  final BluetoothCharacteristic? commandChar;
  final DateTime? startTime;
  final void Function(int ppg, DateTime? timestamp) onTimestampReceived;
  final void Function(DateTime? newStartTime) onSetStartTime;
  final int sampleIndex;
  final VoidCallback onIncrementSampleIndex;
  final VoidCallback onResetSampleIndex;



  const DataPage({
    super.key,
    required this.circularBuffer,
    required this.latestBpm,
    required this.receivedLog,
    required this.notifyChar,
    required this.onDataReceived,
    required this.onBpmReceived,
    required this.ppgChar,
    required this.bpmChar,
    required this.commandChar,
    required this.startTime,
    required this.onTimestampReceived,
    required this.onSetStartTime,
    required this.sampleIndex,
    required this.onIncrementSampleIndex,
    required this.onResetSampleIndex,
  });

  @override
  State<DataPage> createState() => _DataPageState();
}

class _DataPageState extends State<DataPage> with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  int _lastLogLength = 0;

  bool isNotifying = false;
  StreamSubscription<List<int>>? notifySub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoScrollIfNew());
  }

  @override
  void didUpdateWidget(covariant DataPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoScrollIfNew());

    if (widget.ppgChar != oldWidget.ppgChar || widget.bpmChar != oldWidget.bpmChar) {
    setState(() {
      isNotifying = false;
    });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    notifySub?.cancel(); // ✅ notify 해제
    super.dispose();
  }

  void _autoScrollIfNew() {
    if (_scrollController.hasClients &&
        widget.receivedLog.length > _lastLogLength) {
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
      _lastLogLength = widget.receivedLog.length;
    }
  }

  DateTime? sessionStartTime;

StreamSubscription<List<int>>? ppgNotifySub;
void startNotify() async {
  if (isNotifying) return;

  // 시작할 때 한 번만 기준 고정
  final base = widget.startTime ?? DateTime.now();
  if (widget.startTime == null) widget.onSetStartTime(base);
  sessionStartTime = base;

  ppgNotifySub?.cancel();
  int localSampleIndex = 0; // 콜백 전용 로컬 인덱스

  if (widget.commandChar != null) {
    await widget.commandChar!.write(utf8.encode("measure"), withoutResponse: true);
  }

  if (widget.ppgChar != null) {
    ppgNotifySub = widget.ppgChar!.onValueReceived.listen((value) {
      final byteData = ByteData.sublistView(Uint8List.fromList(value));
      for (int i = 0; i + 1 < value.length; i += 2) {
        final ppg = byteData.getUint16(i, Endian.little);

        // ✅ 항상 sessionStartTime(고정값)만 사용
        final ts = sessionStartTime!.add(Duration(milliseconds: localSampleIndex * 4));

        widget.onDataReceived(ppg);
        widget.onTimestampReceived(ppg, ts);

        widget.onIncrementSampleIndex(); // 그래프용 전역 인덱스는 그대로 증가
        localSampleIndex++;              // 콜백 내부 로컬 인덱스 증가
      }
    });
    await widget.ppgChar!.setNotifyValue(true);
  }
  /*
  if (widget.bpmChar != null) {
    widget.bpmChar!.onValueReceived.listen((value) {
      if (value.length >= 2) {
        final bpm = value[1];
        widget.onBpmReceived(bpm);
      }
    });
    widget.bpmChar!.setNotifyValue(true);
  }*/
  setState(() => isNotifying = true);
}




  void stopNotify() async {
    try {
      // ✅ 1. 먼저 listener 제거
    await ppgNotifySub?.cancel();
    ppgNotifySub = null;
    // ✅ 2. 그 다음 BLE Notify 끄기
    if (widget.ppgChar != null) {
      await widget.ppgChar!.setNotifyValue(false);
    }
    if (widget.bpmChar != null) {
      await widget.bpmChar!.setNotifyValue(false);
    }
    // ✅ 3. MCU 측에 stop 명령 전송
    if (widget.commandChar != null) {
      await widget.commandChar!.write(utf8.encode("stop"), withoutResponse: true);
      debugPrint("🛑 MCU에 stop 명령 전송");
    }
  } catch (e) {
    debugPrint("❌ Notify 해제 실패: $e");
  }

   setState(() {
    isNotifying = false;
    //sampleIndex = 0; // ✅ 수신 중단 시 초기화
  });
  }

  List<FlSpot> get graphData {
    final List<FlSpot> spots = [];
    final int len = widget.circularBuffer.length;
    for (int i = 0; i < len; i++) {
      final value = widget.circularBuffer[(i + len) % len];
      if (value != null && value.isFinite && value >= 0 && value <= 1000) {
        spots.add(FlSpot(i.toDouble(), value));
      }
    }
    return spots;
  }

  @override
  Widget build(BuildContext context) {
    final List<FlSpot> spots = graphData;

    double minY = 0;
    double maxY = 100;
    if (spots.isNotEmpty) {
      //그래프 오토 스케일링
      final ys = spots.map((e) => e.y);
      minY = ys.reduce((a, b) => a < b ? a : b);
      maxY = ys.reduce((a, b) => a > b ? a : b);

      //그래프 마진 10% 추가 
      final rawMargin = (maxY - minY) * 0.1;
      final margin = rawMargin.roundToDouble();

      minY = (minY - margin).round().clamp(0, 1000).toDouble();
      maxY = (maxY + margin).round().clamp(minY.toInt() + 10, 1100).toDouble();
    }

    return Scaffold(
      appBar: AppBar(title: const Text("📉 수신 데이터 보기")),
      body: Column(
        children: [
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: isNotifying ? null : startNotify,
                child: const Text("시작"),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                onPressed: isNotifying ? stopNotify : null,
                child: const Text("정지"),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text("실시간 그래프",
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                Row(
                  children: [
                    const Icon(Icons.favorite, color: Colors.red, size: 22),
                    const SizedBox(width: 4),
                    Text(
                      ": ${widget.latestBpm}",
                      style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: Colors.red),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 260,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0),
              child: LineChart(
                LineChartData(
                  minX: 0,
                  maxX: 699,
                  minY: minY,
                  maxY: maxY,
                  lineBarsData: [
                    LineChartBarData(
                      spots: spots,
                      isCurved: true,
                      color: Colors.blue,
                      barWidth: 2,
                      dotData: FlDotData(show: false),
                      belowBarData: BarAreaData(show: false),
                    )
                  ],
                  titlesData: FlTitlesData(
                    bottomTitles: AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                            showTitles: true, reservedSize: 40)),
                    topTitles: AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    rightTitles: AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                  ),
                  gridData: FlGridData(show: true),
                  borderData: FlBorderData(show: true),
                ),
                duration: const Duration(milliseconds: 300),
                curve: Curves.linear,
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text("실시간 수신 로그", style: TextStyle(fontSize: 16)),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              itemCount: widget.receivedLog.length,
              itemBuilder: (context, index) {
                return ListTile(
                    title: Text(widget.receivedLog[index].toString()));
              },
            ),
          ),
        ],
      ),
    );
  }
}
