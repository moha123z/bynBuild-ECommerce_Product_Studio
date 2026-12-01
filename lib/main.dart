import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProductStudioApp());
}

enum AspectPreset {
  square('1:1 (متاجر / إنستغرام)', 1.0, 1080, 1080),
  portrait('4:5 (منشورات المتاجر)', 0.8, 1080, 1350),
  story('9:16 (ستوري / ريلز)', 9 / 16, 1080, 1920),
  wide('16:9 (بانر / ويب)', 16 / 9, 1600, 900);

  final String label;
  final double ratio;
  final int width;
  final int height;
  const AspectPreset(this.label, this.ratio, this.width, this.height);
}

enum StudioThemeBg {
  pureWhite('أبيض استوديو', Color(0xFFFFFFFF), Color(0xFFF3F4F6)),
  warmCream('كريمي دافئ', Color(0xFFFAF6F0), Color(0xFFEDE4D5)),
  softGray('رمادي ناعم', Color(0xFFF1F5F9), Color(0xFFE2E8F0)),
  mintFresh('أخضر نعناعي', Color(0xFFF0FDF4), Color(0xFFDCFCE7));

  final String label;
  final Color topColor;
  final Color bottomColor;
  const StudioThemeBg(this.label, this.topColor, this.bottomColor);
}

class ProductStudioApp extends StatelessWidget {
  const ProductStudioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'استوديو المنتجات',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF0F766E),
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF14B8A6),
        brightness: Brightness.dark,
      ),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const StudioHomePage(),
    );
  }
}

class StudioHomePage extends StatefulWidget {
  const StudioHomePage({super.key});

  @override
  State<StudioHomePage> createState() => _StudioHomePageState();
}

class _StudioHomePageState extends State<StudioHomePage> {
  static const String _kCreditsKey = 'credits_balance';
  static const String _kMonthlyActiveKey = 'monthly_sub_active';
  static const String _kApiKeyPref = 'removebg_api_key';
  static const String _kHistoryKey = 'exported_paths';

  final ImagePicker _picker = ImagePicker();

  int _credits = 5;
  bool _monthlySub = false;
  String _apiKey = const String.fromEnvironment('REMOVE_BG_API_KEY');
  List<String> _exportedFiles = [];

  File? _sourceFile;
  Uint8List? _resultBytes;
  bool _removeBackground = true;
  bool _enhanceLighting = true;
  AspectPreset _selectedPreset = AspectPreset.square;
  StudioThemeBg _selectedBg = StudioThemeBg.pureWhite;

  bool _isProcessing = false;
  String? _errorMessage;
  String? _savedFilePath;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _credits = prefs.getInt(_kCreditsKey) ?? 5;
      _monthlySub = prefs.getBool(_kMonthlyActiveKey) ?? false;
      final savedKey = prefs.getString(_kApiKeyPref);
      if (savedKey != null && savedKey.isNotEmpty) {
        _apiKey = savedKey;
      }
      _exportedFiles = prefs.getStringList(_kHistoryKey) ?? [];
    });
  }

  Future<void> _saveBillingState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kCreditsKey, _credits);
    await prefs.setBool(_kMonthlyActiveKey, _monthlySub);
    await prefs.setStringList(_kHistoryKey, _exportedFiles);
  }

  Future<void> _pickImage(ImageSource source) async {
    setState(() {
      _errorMessage = null;
      _savedFilePath = null;
    });
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        imageQuality: 92,
      );
      if (picked == null) return;
      setState(() {
        _sourceFile = File(picked.path);
        _resultBytes = null;
      });
    } catch (e) {
      setState(() {
        _errorMessage = 'تعذر اختيار الصورة: $e';
      });
    }
  }

  Future<bool> _hasInternet() async {
    try {
      final result = await InternetAddress.lookup('api.remove.bg')
          .timeout(const Duration(seconds: 6));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    }
  }

  Future<Uint8List> _callRemoveBgApi(File imageFile, String apiKey) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('https://api.remove.bg/v1.0/removebg'),
    );
    request.headers['X-Api-Key'] = apiKey.trim();
    request.fields['size'] = 'auto';
    request.files.add(await http.MultipartFile.fromPath('image_file', imageFile.path));

    final streamed = await request.send().timeout(const Duration(seconds: 40));
    final response = await http.Response.fromStream(streamed);

    if (response.statusCode == 200) {
      return response.bodyBytes;
    }

    String detail = 'رمز الحالة ${response.statusCode}';
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map && decoded['errors'] is List && decoded['errors'].isNotEmpty) {
        detail = decoded['errors'].first['title']?.toString() ?? detail;
      }
    } catch (_) {}
    throw Exception('فشل عزل الخلفية: $detail');
  }

  Uint8List _composeStudioImage(Uint8List rawBytes) {
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) {
      throw Exception('تعذر قراءة بيانات الصورة');
    }

    img.Image working = decoded;
    if (_enhanceLighting) {
      working = img.adjustColor(
        working,
        brightness: 1.05,
        contrast: 1.12,
        saturation: 1.08,
      );
    }

    final canvas = img.Image(
      width: _selectedPreset.width,
      height: _selectedPreset.height,
      numChannels: 4,
    );

    final top = _selectedBg.topColor;
    final bot = _selectedBg.bottomColor;
    for (int y = 0; y < canvas.height; y++) {
      final t = canvas.height > 1 ? y / (canvas.height - 1) : 0.0;
      final r = (top.red + (bot.red - top.red) * t).round().clamp(0, 255);
      final g = (top.green + (bot.green - top.green) * t).round().clamp(0, 255);
      final b = (top.blue + (bot.blue - top.blue) * t).round().clamp(0, 255);
      for (int x = 0; x < canvas.width; x++) {
        canvas.setPixelRgba(x, y, r, g, b, 255);
      }
    }

    final maxW = (canvas.width * 0.78).round();
    final maxH = (canvas.height * 0.78).round();
    final resized = img.copyResize(
      working,
      width: working.width >= working.height ? maxW : null,
      height: working.height > working.width ? maxH : null,
      maintainAspect: true,
    );

    final fitW = resized.width > maxW
        ? img.copyResize(resized, width: maxW, maintainAspect: true)
        : resized;
    final fitH = fitW.height > maxH
        ? img.copyResize(fitW, height: maxH, maintainAspect: true)
        : fitW;

    final dstX = ((canvas.width - fitH.width) / 2).round();
    final dstY = ((canvas.height - fitH.height) / 2).round();

    img.compositeImage(canvas, fitH, dstX: dstX, dstY: dstY);
    return Uint8List.fromList(img.encodePng(canvas));
  }

  Future<void> _processAndExport() async {
    if (_sourceFile == null) {
      setState(() {
        _errorMessage = 'اختر صورة المنتج أولًا من المعرض أو الكاميرا.';
      });
      return;
    }

    if (!_monthlySub && _credits <= 0) {
      setState(() {
        _errorMessage = 'رصيد النقاط نفد. فعّل الاشتراك الشهري أو اشحن نقاطًا للمتابعة.';
      });
      return;
    }

    setState(() {
      _isProcessing = true;
      _errorMessage = null;
      _savedFilePath = null;
    });

    try {
      Uint8List workingBytes = await _sourceFile!.readAsBytes();

      if (_removeBackground) {
        if (_apiKey.trim().isEmpty) {
          throw Exception(
            'أدخل مفتاح Remove.bg API في الإعدادات لتفعيل عزل الخلفية بالذكاء الاصطناعي.',
          );
        }
        final online = await _hasInternet();
        if (!online) {
          throw Exception('لا يوجد اتصال بالإنترنت لإتمام عزل الخلفية.');
        }
        workingBytes = await _callRemoveBgApi(_sourceFile!, _apiKey);
      }

      final finalPng = _composeStudioImage(workingBytes);

      final dir = await getApplicationDocumentsDirectory();
      final studioDir = Directory('${dir.path}/product_studio_exports');
      if (!await studioDir.exists()) {
        await studioDir.create(recursive: true);
      }
      final outPath =
          '${studioDir.path}/product_${DateTime.now().millisecondsSinceEpoch}.png';
      final outFile = File(outPath);
      await outFile.writeAsBytes(finalPng, flush: true);

      if (!_monthlySub) {
        _credits = (_credits - 1).clamp(0, 999999);
      }
      _exportedFiles = [outPath, ..._exportedFiles.take(19)];
      await _saveBillingState();

      setState(() {
        _resultBytes = finalPng;
        _savedFilePath = outPath;
      });
    } catch (e) {
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
        });
      }
    }
  }

  Future<void> _openSettingsDialog() async {
    final controller = TextEditingController(text: _apiKey);
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('إعدادات الذكاء الاصطناعي والنقاط'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: controller,
                    decoration: const InputDecoration(
                      labelText: 'مفتاح Remove.bg API',
                      hintText: 'أدخل المفتاح هنا',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  SwitchListTile(
                    title: const Text('اشتراك شهري غير محدود'),
                    subtitle: const Text('إلغاء خصم النقطة لكل صورة'),
                    value: _monthlySub,
                    onChanged: (v) async {
                      setState(() => _monthlySub = v);
                      await _saveBillingState();
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      setState(() => _credits += 25);
                      await _saveBillingState();
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    icon: const Icon(Icons.add_card),
                    label: const Text('إضافة +25 نقطة للرصيد المحلي'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () async {
                  final prefs = await SharedPreferences.getInstance();
                  final newKey = controller.text.trim();
                  await prefs.setString(_kApiKeyPref, newKey);
                  setState(() => _apiKey = newKey);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('حفظ'),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final planBadge = _monthlySub ? 'اشتراك شهري نشط' : 'الرصيد: $_credits نقطة';

    return Scaffold(
      appBar: AppBar(
        title: const Text('استوديو صور المنتجات'),
        actions: [
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Chip(
                label: Text(planBadge),
              ),
            ),
          ),
          IconButton(
            onPressed: _openSettingsDialog,
            icon: const Icon(Icons.settings),
            tooltip: 'الإعدادات',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Container(
              height: 290,
              width: double.infinity,
              alignment: Alignment.center,
              child: _isProcessing
                  ? const Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('جاري معالجة صورة المنتج وتجهيز الاستوديو...'),
                      ],
                    )
                  : _resultBytes != null
                      ? Image.memory(_resultBytes!, fit: BoxFit.contain)
                      : _sourceFile != null
                          ? Image.file(_sourceFile!, fit: BoxFit.contain)
                          : const Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.photo_camera_back_outlined, size: 52),
                                SizedBox(height: 10),
                                Text('اختر صورة منتج لبدء التجهيز'),
                              ],
                            ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isProcessing ? null : () => _pickImage(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library),
                  label: const Text('من المعرض'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isProcessing ? null : () => _pickImage(ImageSource.camera),
                  icon: const Icon(Icons.camera_alt),
                  label: const Text('تصوير منتج'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            title: const Text('عزل الخلفية بالذكاء الاصطناعي'),
            subtitle: Text(
              _apiKey.trim().isEmpty
                  ? 'يتطلب مفتاح API في الإعدادات'
                  : 'جاهز عبر Remove.bg API',
            ),
            value: _removeBackground,
            onChanged: _isProcessing
                ? null
                : (val) => setState(() => _removeBackground = val),
          ),
          SwitchListTile(
            title: const Text('تحسين الإضاءة والتباين'),
            value: _enhanceLighting,
            onChanged: _isProcessing
                ? null
                : (val) => setState(() => _enhanceLighting = val),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<AspectPreset>(
            value: _selectedPreset,
            decoration: const InputDecoration(
              labelText: 'أبعاد منصة البيع',
              border: OutlineInputBorder(),
            ),
            items: AspectPreset.values
                .map((p) => DropdownMenuItem(value: p, child: Text(p.label)))
                .toList(),
            onChanged: _isProcessing
                ? null
                : (val) {
                    if (val != null) setState(() => _selectedPreset = val);
                  },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<StudioThemeBg>(
            value: _selectedBg,
            decoration: const InputDecoration(
              labelText: 'خلفية الاستوديو',
              border: OutlineInputBorder(),
            ),
            items: StudioThemeBg.values
                .map((b) => DropdownMenuItem(value: b, child: Text(b.label)))
                .toList(),
            onChanged: _isProcessing
                ? null
                : (val) {
                    if (val != null) setState(() => _selectedBg = val);
                  },
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _isProcessing ? null : _processAndExport,
            icon: const Icon(Icons.auto_fix_high),
            label: Text(
              _monthlySub
                  ? 'توليد وحفظ صورة الاستوديو (اشتراك شهري)'
                  : 'توليد وحفظ صورة الاستوديو (1 نقطة)',
            ),
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 12),
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _errorMessage!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _isProcessing ? null : _processAndExport,
                      icon: const Icon(Icons.refresh),
                      label: const Text('إعادة المحاولة'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_savedFilePath != null) ...[
            const SizedBox(height: 12),
            Card(
              child: ListTile(
                leading: const Icon(Icons.check_circle),
                title: const Text('تم حفظ الصورة النهائية بنجاح'),
                subtitle: Text(_savedFilePath!, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
          if (_exportedFiles.isNotEmpty) ...[
            const SizedBox(height: 20),
            const Text(
              'الصور المصدّرة مؤخرًا',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 8),
            ..._exportedFiles.map(
              (path) => ListTile(
                dense: true,
                leading: const Icon(Icons.image_outlined),
                title: Text(
                  path.split('/').last,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () {
                  final f = File(path);
                  if (f.existsSync()) {
                    setState(() {
                      _resultBytes = f.readAsBytesSync();
                      _savedFilePath = path;
                    });
                  }
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
