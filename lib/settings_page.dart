// ✅ settings_page.dart
import 'package:flutter/material.dart';

class SettingsPage extends StatefulWidget {
  final bool isConnected;
  final VoidCallback onDisconnect;
  final bool autoClearDataOnDisconnect;
  final ValueChanged<bool> onAutoClearChanged;
  final VoidCallback onClearDataPressed;

  final bool autoSaveEnabled;
  final ValueChanged<bool> onAutoSaveChanged;
  final VoidCallback onManualSavePressed;

  final int autoSaveIntervalMinutes;
  final ValueChanged<int> onAutoSaveIntervalChanged;

  final VoidCallback onSelectAutoSaveDirectory;
  final List<int> receivedLog;

  final int autoSaveDurationSeconds;
  final ValueChanged<int> onAutoSaveDurationChanged;

  const SettingsPage({
    super.key,
    required this.isConnected,
    required this.onDisconnect,
    required this.autoClearDataOnDisconnect,
    required this.onAutoClearChanged,
    required this.onClearDataPressed,
    required this.autoSaveEnabled,
    required this.onAutoSaveChanged,
    required this.onManualSavePressed,
    required this.autoSaveIntervalMinutes,
    required this.onAutoSaveIntervalChanged,
    required this.onSelectAutoSaveDirectory,
    required this.receivedLog,
    required this.autoSaveDurationSeconds,
    required this.onAutoSaveDurationChanged,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _intervalController = TextEditingController();
  final TextEditingController _durationController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _intervalController.text = widget.autoSaveIntervalMinutes.toString();
    _durationController.text = widget.autoSaveDurationSeconds.toString();
  }

  @override
  void dispose() {
    _intervalController.dispose();
    _durationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("⚙️ 설정")),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: ListView(
          children: [
            Row(
              children: [
                const Text("연결 해제 시 데이터 삭제"),
                Switch(
                  value: widget.autoClearDataOnDisconnect,
                  onChanged: widget.onAutoClearChanged,
                ),
              ],
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: widget.onClearDataPressed,
              child: const Text("📛 수신 데이터 수동 삭제"),
            ),
            const SizedBox(height: 24),
            const Divider(),
            const SizedBox(height: 16),
            const Text("📝 데이터 저장 설정", style: TextStyle(fontWeight: FontWeight.bold)),
            Row(
              children: [
                const Text("자동 저장 활성화"),
                Switch(
                  value: widget.autoSaveEnabled,
                  onChanged: widget.onAutoSaveChanged,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _intervalController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: "저장 간격 (분)",
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    final minutes = int.tryParse(_intervalController.text);
                    if (minutes != null && minutes > 0) {
                      widget.onAutoSaveIntervalChanged(minutes);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('✅ 저장 주기: $minutes분')),
                      );
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('⚠️ 유효한 숫자를 입력하세요')),
                      );
                    }
                  },
                  child: const Text("적용"),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _durationController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: "최근 저장할 시간 (초)",
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    final seconds = int.tryParse(_durationController.text);
                    final maxSeconds = widget.autoSaveIntervalMinutes * 60;

                    if (seconds == null || seconds <= 0) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('⚠️ 유효한 숫자를 입력하세요')),
                      );
                      return;
                    }

                    if (seconds > maxSeconds) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('⚠️ 저장 범위는 자동 저장 주기(${maxSeconds ~/ 60}분)보다 작아야 합니다.')),
                      );
                      return;
                    }

                    widget.onAutoSaveDurationChanged(seconds);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('✅ 저장 범위: 최근 $seconds초')),
                    );
                  },
                  child: const Text("적용"),
                ),
              ],
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: widget.onSelectAutoSaveDirectory,
              child: const Text("📁 자동 저장 위치 선택"),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: widget.onManualSavePressed,
              child: const Text("💾 수동 저장 (TXT 파일)"),
            ),
          ],
        ),
      ),
    );
  }
}
