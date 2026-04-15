import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:usb_serial/usb_serial.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final usbService = UsbService();
  runApp(MyApp(usbService: usbService));
}

class MyApp extends StatelessWidget {
  final UsbService usbService;
  const MyApp({super.key, required this.usbService});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Arduino USB Test',
      theme: ThemeData.dark(),
      home: Builder(
        builder: (context) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            usbService.rescan();
          });
          return HomePage(usbService: usbService);
        },
      ),
    );
  }
}

class UsbService extends ChangeNotifier {
  UsbPort? _port;
  StreamSubscription? _usbEventSub;
  StreamSubscription? _rxSub;

  String status = '미연결';
  String log = '';

  UsbService() {
    _listenUsbEvents();
  }

  Future<void> _init() async {
    status = 'USB 스캔 중...';
    log += '\n=== _init 호출 ===';
    notifyListeners();

    try {
      final devices = await UsbSerial.listDevices();
      log += '\n찾은 장치 수: ${devices.length}';

      for (var d in devices) {
        log += '\n- vid:${d.vid}, pid:${d.pid}, name:${d.productName}, manu:${d.manufacturerName}';
      }

      UsbDevice? arduino;
      for (var d in devices) {
        final product = (d.productName ?? '').toLowerCase();
        final manufacturer = (d.manufacturerName ?? '').toLowerCase();

        final isArduinoBoard =
            product.contains('arduino leonardo') ||
            product.contains('arduino uno') ||
            product.contains('arduino');

        final isArduinoMaker =
            manufacturer.contains('arduino') ||
            manufacturer.contains('wch') ||     // CH340 계열 가능성[web:387][web:389]
            manufacturer.contains('1a86');      // 일부 장치 식별 참고용[web:389]

        if (isArduinoBoard || isArduinoMaker) {
          arduino = d;
          break;
        }
      }

      if (arduino == null) {
        status = 'Arduino를 찾을 수 없음';
        log += '\n[ERR] 필터에 맞는 장치 없음';
        notifyListeners();
        return;
      }

      final port = await arduino.create();
      if (port == null) {
        status = '포트 생성 실패';
        log += '\n[ERR] port == null';
        notifyListeners();
        return;
      }

      final opened = await port.open();
      if (!opened) {
        status = '포트 열기 실패';
        log += '\n[ERR] port.open 실패';
        notifyListeners();
        return;
      }

      await port.setDTR(true);
      await port.setRTS(true);

      await port.setPortParameters(
        9600,
        UsbPort.DATABITS_8,
        UsbPort.STOPBITS_1,
        UsbPort.PARITY_NONE,
      );

      _rxSub?.cancel();
      _rxSub = port.inputStream
          ?.map((Uint8List d) => d.toList())
          .transform(utf8.decoder)
          .listen((data) {
        log += '\n[RX] $data';
        notifyListeners();
      });

      _port = port;
      status = '연결됨: ${arduino.productName ?? 'Arduino'}';
      log += '\n포트 설정 완료';
      notifyListeners();
    } catch (e) {
      status = 'USB 설정 중 오류';
      log += '\n[EXCEPTION] $e';
      notifyListeners();
    }
  }

  void _listenUsbEvents() {
    _usbEventSub = UsbSerial.usbEventStream?.listen((UsbEvent event) {
      log += '\n[USB EVENT] ${event.event} - ${event.device}';
      notifyListeners();

      if (event.event == UsbEvent.ACTION_USB_ATTACHED) {
        _init();
      } else if (event.event == UsbEvent.ACTION_USB_DETACHED) {
        _rxSub?.cancel();
        _rxSub = null;
        _port?.close();
        _port = null;
        status = '미연결 (장치 분리됨)';
        notifyListeners();
      }
    });
  }

  Future<void> rescan() async {
    await _init();
  }

  Future<void> send(String cmd) async {
    if (_port == null) {
      log += '\n[ERR] 포트가 열려 있지 않습니다.';
      notifyListeners();
      return;
    }

    final data = utf8.encode(cmd);
    await _port!.write(data);
    log += '\n[TX] "$cmd" (${data.length} bytes)';
    notifyListeners();
  }

  @override
  void dispose() {
    _usbEventSub?.cancel();
    _rxSub?.cancel();
    _port?.close();
    super.dispose();
  }
}

class HomePage extends StatelessWidget {
  final UsbService usbService;
  const HomePage({super.key, required this.usbService});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: usbService,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text('Arduino USB Test')),
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('상태: ${usbService.status}'),
                const SizedBox(height: 12),
                Row(
                  children: [
                    ElevatedButton(
                      onPressed: usbService.rescan,
                      child: const Text('USB 다시 스캔'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () => usbService.send('P\n'),
                      child: const Text('P 보내기'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () => usbService.send('F\n'),
                      child: const Text('F 보내기'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text('로그'),
                const SizedBox(height: 8),
                Expanded(
                  child: SingleChildScrollView(
                    child: Text(
                      usbService.log,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}