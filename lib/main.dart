import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';               // SystemChrome
import 'package:shared_preferences/shared_preferences.dart';
import 'package:usb_serial/usb_serial.dart';
import 'package:webview_flutter/webview_flutter.dart';

const String _urlKey = 'quiz_web_url';
const String _defaultUrl = 'http://effulgent-faloodeh-d4df1d.netlify.app/'; // ← 실제 서비스 주소로 바꾸세요

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 가로 모드 고정
  SystemChrome.setPreferredOrientations(
    [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
  );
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

/* ------------------------------------------------------------------ */
/*                           USB Service (변경 없음)                  */
/* ------------------------------------------------------------------ */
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
            manufacturer.contains('wch') ||
            manufacturer.contains('1a86');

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

/* ------------------------------------------------------------------ */
/*                           HomePage (WebView)                      */
/* ------------------------------------------------------------------ */
class HomePage extends StatefulWidget {
  final UsbService usbService;
  const HomePage({super.key, required this.usbService});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final WebViewController _controller;
  String _currentUrl = _defaultUrl;   // 저장된 URL을 관리

  @override
  void initState() {
    super.initState();
    _loadSavedUrl();   // 앱 시작 시 저장된 URL 읽기

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // 파일 URL 로드 시 필요 (assets/html/... 같은 경우)
      // JS → Flutter 브릿지
      ..addJavaScriptChannel(
        'AppBridge',
        onMessageReceived: (JavaScriptMessage message) {
          if (message.message == 'QUIZ_COMPLETE') {
            widget.usbService.send('P\n');
          }
        },
      )
      // 초기 로드
      ..loadRequest(Uri.parse(_currentUrl));
  }

  Future<void> _loadSavedUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_urlKey);
    if (saved != null && saved.isNotEmpty) {
      setState(() => _currentUrl = saved);
    }
  }

  Future<void> _saveUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_urlKey, url);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: WebViewWidget(controller: _controller),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showSettingsDialog(context),
        child: const Icon(Icons.settings),
      ),
    );
  }

  // ---------- 설정 다이얼로그 ----------
  Future<void> _showSettingsDialog(BuildContext ctx) async {
    final urlCtrl = TextEditingController(text: _currentUrl);
    final prefs = await SharedPreferences.getInstance();

    return showDialog(
      context: ctx,
      builder: (_) => AlertDialog(
        title: const Text('설정'),
        content: SingleChildScrollView(
          child: ListBody(
            children: [
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(labelText: 'Quiz 웹 URL'),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 12),
              const Text('아두이노 연결 상태:'),
              Text(
                widget.usbService.status,
                style: TextStyle(
                  color: widget.usbService.status.startsWith('연결됨')
                      ? Colors.green
                      : Colors.red,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  ElevatedButton(
                    onPressed: widget.usbService.rescan,
                    child: const Text('USB 다시 스캔'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () => widget.usbService.send('P\n'),
                    child: const Text('P 보내기'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () => widget.usbService.send('F\n'),
                    child: const Text('F 보내기'),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('취소'),
          ),
          ElevatedButton(
            onPressed: () async {
              final raw = urlCtrl.text.trim();
              if (raw.isEmpty) return;

              // 스킴이 없으면 https:// 추가
              final uriString = raw.startsWith('http://') ||
                      raw.startsWith('https://')
                  ? raw
                  : 'https://$raw';

              await _saveUrl(uriString);
              setState(() => _currentUrl = uriString);

              // WebView에 새 URL 적용 + 캐시 초기화 + 강제 리로드
              await _controller.clearCache();               // 선택적이지만 권장
              await _controller.loadRequest(Uri.parse(uriString));
              await _controller.reload();                   // 캐시 무시하고 최신 내용 로드

              if (mounted) Navigator.of(ctx).pop();
            },
            child: const Text('저장 및 적용'),
          ),
        ],
      ),
    );
  }
}