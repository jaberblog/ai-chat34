import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

// ---------------------------------------------------------------------------
// ذخیره تنظیمات
// ---------------------------------------------------------------------------
class SettingsStore {
  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppSettings(
      baseUrl: prefs.getString('baseUrl') ?? 'https://api.openai.com/v1',
      apiKey: prefs.getString('apiKey') ?? '',
      model: prefs.getString('model') ?? '',
      systemPrompt: prefs.getString('systemPrompt') ?? defaultSystemPrompt,
      maxHistoryMessages: prefs.getInt('maxHistoryMessages') ?? 10,
      includeLastCode: prefs.getBool('includeLastCode') ?? true,
      forceJson: prefs.getBool('forceJson') ?? false,
    );
  }

  static Future<void> save(AppSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('baseUrl', s.baseUrl);
    await prefs.setString('apiKey', s.apiKey);
    await prefs.setString('model', s.model);
    await prefs.setString('systemPrompt', s.systemPrompt);
    await prefs.setInt('maxHistoryMessages', s.maxHistoryMessages);
    await prefs.setBool('includeLastCode', s.includeLastCode);
    await prefs.setBool('forceJson', s.forceJson);
  }
}

// ---------------------------------------------------------------------------
// ذخیره گفتگوها و عکس‌ها روی دیسک
// ---------------------------------------------------------------------------
class StorageService {
  Directory? _dir;

  Future<Directory> _baseDir() async {
    if (_dir != null) return _dir!;
    final dir = await getApplicationSupportDirectory();
    final appDir = Directory(
      '${dir.path}${Platform.pathSeparator}ai_code_chat',
    );
    if (!await appDir.exists()) {
      await appDir.create(recursive: true);
    }
    _dir = appDir;
    return appDir;
  }

  Future<File> _conversationsFile() async {
    final dir = await _baseDir();
    return File('${dir.path}${Platform.pathSeparator}conversations.json');
  }

  Future<List<Conversation>> loadConversations() async {
    try {
      final file = await _conversationsFile();
      if (!await file.exists()) return [];
      final content = await file.readAsString();
      if (content.trim().isEmpty) return [];
      final decoded = jsonDecode(content);
      if (decoded is! List) return [];
      final list = decoded
          .whereType<Map>()
          .map((e) => Conversation.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return list;
    } catch (_) {
      return [];
    }
  }

  Future<void> saveConversations(List<Conversation> conversations) async {
    try {
      final file = await _conversationsFile();
      final data = jsonEncode(conversations.map((c) => c.toJson()).toList());
      await file.writeAsString(data);
    } catch (_) {
      // خطای ذخیره نباید برنامه را متوقف کند
    }
  }

  /// عکس پیوست را روی دیسک ذخیره می‌کند و مسیرش را برمی‌گرداند
  Future<String> saveImage(Uint8List bytes) async {
    final dir = await _baseDir();
    final imagesDir = Directory('${dir.path}${Platform.pathSeparator}images');
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }
    final ext = extensionForImage(bytes);
    final file = File(
      '${imagesDir.path}${Platform.pathSeparator}${newId()}.$ext',
    );
    await file.writeAsBytes(bytes);
    return file.path;
  }
}

String mimeForImage(Uint8List b) {
  if (b.length >= 4 && b[0] == 0x89 && b[1] == 0x50) return 'image/png';
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
  if (b.length >= 4 && b[0] == 0x47 && b[1] == 0x49) return 'image/gif';
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[8] == 0x57 &&
      b[9] == 0x45) {
    return 'image/webp';
  }
  return 'image/png';
}

String extensionForImage(Uint8List b) {
  switch (mimeForImage(b)) {
    case 'image/jpeg':
      return 'jpg';
    case 'image/gif':
      return 'gif';
    case 'image/webp':
      return 'webp';
    default:
      return 'png';
  }
}

// ---------------------------------------------------------------------------
// ارتباط با API سازگار با OpenAI
// ---------------------------------------------------------------------------
class ApiException implements Exception {
  final String message;
  ApiException(this.message);
  @override
  String toString() => message;
}

class ApiService {
  http.Client? _client;

  void cancel() {
    _client?.close();
    _client = null;
  }

  static String normalizeBaseUrl(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.endsWith('/chat/completions')) {
      u = u.substring(0, u.length - '/chat/completions'.length);
    }
    if (u.endsWith('/models')) {
      u = u.substring(0, u.length - '/models'.length);
    }
    return u;
  }

  Map<String, String> _headers(AppSettings s) {
    return {
      'Content-Type': 'application/json',
      if (s.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${s.apiKey.trim()}',
    };
  }

  String _errorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['error'] is Map) {
        final msg = decoded['error']['message'];
        if (msg != null) return 'خطای API (${response.statusCode}): $msg';
      }
      if (decoded is Map && decoded['error'] != null) {
        return 'خطای API (${response.statusCode}): ${decoded['error']}';
      }
    } catch (_) {}
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final short = body.length > 400 ? '${body.substring(0, 400)}…' : body;
    return 'خطای API (${response.statusCode}): $short';
  }

  /// دریافت لیست مدل‌ها از GET /models
  Future<List<String>> fetchModels(AppSettings settings) async {
    final base = normalizeBaseUrl(settings.baseUrl);
    if (base.isEmpty) throw ApiException('آدرس API خالی است.');
    final client = http.Client();
    try {
      final response = await client
          .get(Uri.parse('$base/models'), headers: _headers(settings))
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw ApiException(_errorMessage(response));
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final ids = <String>[];
      if (decoded is Map && decoded['data'] is List) {
        for (final item in decoded['data'] as List) {
          if (item is Map && item['id'] != null) {
            ids.add(item['id'].toString());
          } else if (item is String) {
            ids.add(item);
          }
        }
      } else if (decoded is List) {
        for (final item in decoded) {
          if (item is Map && item['id'] != null) ids.add(item['id'].toString());
          if (item is String) ids.add(item);
        }
      }
      ids.sort();
      return ids;
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException('اتصال به API ناموفق بود: $e');
    } finally {
      client.close();
    }
  }

  /// ارسال گفتگو به POST /chat/completions و برگرداندن متن پاسخ
  Future<String> chat(
    AppSettings settings,
    List<Map<String, dynamic>> messages,
  ) async {
    final base = normalizeBaseUrl(settings.baseUrl);
    if (base.isEmpty) throw ApiException('آدرس API خالی است.');
    if (settings.model.trim().isEmpty) {
      throw ApiException('مدلی انتخاب نشده است. از تنظیمات مدل را انتخاب کن.');
    }

    final body = <String, dynamic>{
      'model': settings.model.trim(),
      'messages': messages,
      'stream': false,
      if (settings.forceJson) 'response_format': {'type': 'json_object'},
    };

    final client = http.Client();
    _client = client;
    try {
      final response = await client
          .post(
            Uri.parse('$base/chat/completions'),
            headers: _headers(settings),
            body: jsonEncode(body),
          )
          .timeout(const Duration(minutes: 5));

      if (response.statusCode != 200) {
        throw ApiException(_errorMessage(response));
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map &&
          decoded['choices'] is List &&
          (decoded['choices'] as List).isNotEmpty) {
        final choice = (decoded['choices'] as List).first;
        if (choice is Map && choice['message'] is Map) {
          final content = choice['message']['content'];
          if (content is String && content.trim().isNotEmpty) return content;
          if (content is List) {
            final parts = <String>[];
            for (final part in content) {
              if (part is Map && part['text'] != null) {
                parts.add(part['text'].toString());
              }
            }
            if (parts.isNotEmpty) return parts.join('\n');
          }
        }
      }
      final rawBody = utf8.decode(response.bodyBytes, allowMalformed: true);
      throw ApiException(
        'پاسخ API قابل خواندن نبود: '
        '${rawBody.length > 300 ? rawBody.substring(0, 300) : rawBody}',
      );
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException(
        'درخواست ناموفق بود (شاید لغو شد یا اینترنت قطع است): $e',
      );
    } finally {
      if (identical(_client, client)) _client = null;
      client.close();
    }
  }
}

// ---------------------------------------------------------------------------
// ساخت پیام‌های ارسالی با مصرف توکن کم
// ---------------------------------------------------------------------------
/// قوانین صرفه‌جویی توکن:
/// - فقط آخرین maxHistoryMessages پیام ارسال می‌شود.
/// - درخواست‌های قدیمی‌تر فقط به صورت خلاصه یک‌خطی می‌روند.
/// - کد کامل فقط برای آخرین پاسخ دستیار ارسال می‌شود (برای ویرایش)؛
///   پاسخ‌های قبلی فقط با خلاصه و لیست فایل‌ها می‌روند.
/// - عکس فقط برای آخرین پیام کاربر ارسال می‌شود.
Future<List<Map<String, dynamic>>> buildApiMessages(
  Conversation conversation,
  AppSettings settings,
) async {
  final result = <Map<String, dynamic>>[
    {'role': 'system', 'content': settings.systemPrompt},
  ];

  final all = conversation.messages.where((m) => !m.isError).toList();
  if (all.isEmpty) return result;

  final limit = settings.maxHistoryMessages.clamp(1, 100).toInt();
  final startIndex = all.length > limit ? all.length - limit : 0;
  final older = all.sublist(0, startIndex);
  final recent = all.sublist(startIndex);

  if (older.isNotEmpty) {
    final lines = <String>[];
    for (final m in older) {
      if (m.isUser && m.text.trim().isNotEmpty) {
        var t = m.text.trim().replaceAll('\n', ' ');
        if (t.length > 140) t = '${t.substring(0, 140)}…';
        lines.add('- درخواست کاربر: $t');
      } else if (m.isAssistant && m.summary.trim().isNotEmpty) {
        var t = m.summary.trim().replaceAll('\n', ' ');
        if (t.length > 140) t = '${t.substring(0, 140)}…';
        lines.add('- نتیجه قبلی: $t');
      }
    }
    if (lines.isNotEmpty) {
      result.add({
        'role': 'system',
        'content':
            'خلاصه بخش قدیمی‌تر گفتگو (برای صرفه‌جویی توکن، کد کامل حذف شده):\n${lines.join('\n')}',
      });
    }
  }

  // آخرین پیام کاربر و آخرین پاسخ دستیار را پیدا کن
  String? lastUserId;
  String? lastAssistantId;
  for (final m in recent.reversed) {
    if (lastUserId == null && m.isUser) lastUserId = m.id;
    if (lastAssistantId == null && m.isAssistant) lastAssistantId = m.id;
  }

  for (final m in recent) {
    if (m.isUser) {
      final isLastUser = m.id == lastUserId;
      if (isLastUser && m.imagePaths.isNotEmpty) {
        final content = <Map<String, dynamic>>[
          {
            'type': 'text',
            'text': m.text.trim().isEmpty
                ? 'این عکس را بررسی کن و کد اصلاح‌شده کامل را برگردان.'
                : m.text,
          },
        ];
        for (final path in m.imagePaths) {
          try {
            final bytes = await File(path).readAsBytes();
            content.add({
              'type': 'image_url',
              'image_url': {
                'url':
                    'data:${mimeForImage(bytes)};base64,${base64Encode(bytes)}',
              },
            });
          } catch (_) {
            // عکس پیدا نشد؛ نادیده بگیر
          }
        }
        result.add({'role': 'user', 'content': content});
      } else {
        var text = m.text;
        if (m.imagePaths.isNotEmpty) {
          text =
              '$text\n[در این پیام ${m.imagePaths.length} عکس پیوست بود که برای صرفه‌جویی توکن دوباره ارسال نشد.]';
        }
        result.add({'role': 'user', 'content': text});
      }
    } else if (m.isAssistant) {
      final isLastAssistant = m.id == lastAssistantId;
      if (isLastAssistant &&
          settings.includeLastCode &&
          m.rawResponse.isNotEmpty &&
          m.rawResponse.length <= 60000) {
        // کد کامل آخرین پاسخ، تا مدل بتواند همان را ویرایش کند
        result.add({'role': 'assistant', 'content': m.rawResponse});
      } else if (m.hasFiles) {
        final buffer = StringBuffer();
        if (m.summary.isNotEmpty) buffer.writeln(m.summary);
        buffer.writeln(
          'فایل‌های تولیدشده قبلی (کد کامل برای صرفه‌جویی توکن حذف شده):',
        );
        for (final f in m.files) {
          buffer.writeln('- ${f.path}: ${f.description}');
        }
        result.add({'role': 'assistant', 'content': buffer.toString()});
      } else {
        result.add({
          'role': 'assistant',
          'content': m.summary.isNotEmpty ? m.summary : m.text,
        });
      }
    }
  }

  return result;
}

// ---------------------------------------------------------------------------
// تجزیه پاسخ JSON هوش مصنوعی
// ---------------------------------------------------------------------------
({List<AiFile> files, String summary}) parseAiResponse(String raw) {
  var text = raw.trim();

  // حذف بلوک markdown اگر مدل اشتباهاً فرستاده باشد
  if (text.startsWith('```')) {
    final firstNewline = text.indexOf('\n');
    if (firstNewline != -1) text = text.substring(firstNewline + 1);
    if (text.endsWith('```')) {
      text = text.substring(0, text.length - 3).trim();
    }
  }

  // فقط بخش بین اولین { و آخرین } را بردار
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start != -1 && end > start) {
    text = text.substring(start, end + 1);
  }

  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      final files = <AiFile>[];
      if (decoded['files'] is List) {
        for (final item in decoded['files'] as List) {
          if (item is Map) {
            files.add(AiFile.fromJson(Map<String, dynamic>.from(item)));
          }
        }
      }
      final summary = (decoded['summary'] ?? '').toString();
      if (files.isNotEmpty || summary.isNotEmpty) {
        return (files: files, summary: summary);
      }
    }
  } catch (_) {
    // JSON معتبر نبود؛ متن خام به عنوان خلاصه نمایش داده می‌شود
  }

  return (files: <AiFile>[], summary: raw.trim());
}

// ---------------------------------------------------------------------------
// ساخت فایل ZIP از کدهای تولیدشده
// ---------------------------------------------------------------------------
class ZipService {
  static String sanitizePath(String path) {
    var p = path.trim().replaceAll('\\', '/');
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    final parts = p
        .split('/')
        .where((part) => part.isNotEmpty && part != '.' && part != '..')
        .toList();
    if (parts.isEmpty) return 'file.txt';
    return parts.join('/');
  }

  static Uint8List buildZip(ChatMessage message) {
    final archive = Archive();
    final usedNames = <String>{};

    for (final file in message.files) {
      var name = sanitizePath(file.path);
      // جلوگیری از نام تکراری داخل زیپ
      if (usedNames.contains(name)) {
        final dot = name.lastIndexOf('.');
        var counter = 2;
        String candidate;
        do {
          candidate = dot > 0
              ? '${name.substring(0, dot)}_$counter${name.substring(dot)}'
              : '${name}_$counter';
          counter++;
        } while (usedNames.contains(candidate));
        name = candidate;
      }
      usedNames.add(name);
      final bytes = utf8.encode(file.code);
      archive.add(ArchiveFile.bytes(name, bytes));
    }

    // خلاصه و توضیح فایل‌ها هم داخل زیپ گذاشته می‌شود
    if (!usedNames.contains('AI_SUMMARY.md')) {
      final buffer = StringBuffer()
        ..writeln('# خلاصه پروژه')
        ..writeln()
        ..writeln(message.summary)
        ..writeln()
        ..writeln('## فایل‌ها');
      for (final file in message.files) {
        buffer
          ..writeln()
          ..writeln('### `${sanitizePath(file.path)}`')
          ..writeln(file.description);
      }
      final bytes = utf8.encode(buffer.toString());
      archive.add(ArchiveFile.bytes('AI_SUMMARY.md', bytes));
    }

    final encoded = ZipEncoder().encodeBytes(archive);
    if (encoded.isEmpty) {
      throw Exception('ساخت فایل ZIP ناموفق بود.');
    }
    return encoded;
  }
}
