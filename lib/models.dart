import 'dart:convert';

/// یک فایل تولیدشده توسط هوش مصنوعی
class AiFile {
  final String path;
  final String code;
  final String description;

  const AiFile({
    required this.path,
    required this.code,
    required this.description,
  });

  factory AiFile.fromJson(Map<String, dynamic> json) {
    return AiFile(
      path: (json['path'] ?? 'file.txt').toString(),
      code: (json['code'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
    'path': path,
    'code': code,
    'description': description,
  };
}

/// یک پیام در گفتگو
/// role: user | assistant | error
class ChatMessage {
  final String id;
  final String role;
  final String text;
  final List<String> imagePaths;
  final List<AiFile> files;
  final String summary;
  final String rawResponse;
  final DateTime createdAt;

  ChatMessage({
    required this.id,
    required this.role,
    this.text = '',
    this.imagePaths = const [],
    this.files = const [],
    this.summary = '',
    this.rawResponse = '',
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  bool get isUser => role == 'user';
  bool get isAssistant => role == 'assistant';
  bool get isError => role == 'error';
  bool get hasFiles => files.isNotEmpty;

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: (json['id'] ?? '').toString(),
      role: (json['role'] ?? 'user').toString(),
      text: (json['text'] ?? '').toString(),
      imagePaths: ((json['imagePaths'] as List?) ?? [])
          .map((e) => e.toString())
          .toList(),
      files: ((json['files'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => AiFile.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      summary: (json['summary'] ?? '').toString(),
      rawResponse: (json['rawResponse'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'role': role,
    'text': text,
    'imagePaths': imagePaths,
    'files': files.map((f) => f.toJson()).toList(),
    'summary': summary,
    'rawResponse': rawResponse,
    'createdAt': createdAt.toIso8601String(),
  };
}

/// یک گفتگوی کامل
class Conversation {
  final String id;
  String title;
  final DateTime createdAt;
  DateTime updatedAt;
  final List<ChatMessage> messages;

  Conversation({
    required this.id,
    required this.title,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<ChatMessage>? messages,
  }) : createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? DateTime.now(),
       messages = messages ?? [];

  ChatMessage? get lastAssistantWithFiles {
    for (final m in messages.reversed) {
      if (m.isAssistant && m.hasFiles) return m;
    }
    return null;
  }

  factory Conversation.fromJson(Map<String, dynamic> json) {
    return Conversation(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? 'گفتگو').toString(),
      createdAt:
          DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse((json['updatedAt'] ?? '').toString()) ??
          DateTime.now(),
      messages: ((json['messages'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'messages': messages.map((m) => m.toJson()).toList(),
  };

  String encode() => jsonEncode(toJson());
}

/// تنظیمات برنامه
class AppSettings {
  String baseUrl;
  String apiKey;
  String model;
  String systemPrompt;

  /// حداکثر تعداد پیام قبلی که برای مدل ارسال می‌شود (برای صرفه‌جویی توکن)
  int maxHistoryMessages;

  /// کد کامل آخرین پاسخ در پیام بعدی ارسال شود؟ (برای ویرایش کد لازم است)
  bool includeLastCode;

  /// استفاده از response_format=json_object (فقط بعضی APIها پشتیبانی می‌کنند)
  bool forceJson;

  AppSettings({
    this.baseUrl = 'https://api.openai.com/v1',
    this.apiKey = '',
    this.model = '',
    this.systemPrompt = defaultSystemPrompt,
    this.maxHistoryMessages = 10,
    this.includeLastCode = true,
    this.forceJson = false,
  });

  bool get isConfigured => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty;
}

const String defaultSystemPrompt = '''
تو یک دستیار برنامه‌نویسی هستی که وظیفه‌اش تولید کد و ارائه آن به صورت ساختاریافته است.

### قوانین خروجی (بسیار مهم):
1. خروجی تو باید فقط و فقط یک آبجکت JSON معتبر باشد. هیچ متن اضافه‌ای قبل یا بعد از JSON ننویس.
2. از بلوک‌های markdown مثل ```json استفاده نکن. فقط JSON خام برگردان.
3. ساختار JSON باید دقیقاً به شکل زیر باشد:

{
  "files": [
    {
      "path": "مسیر کامل فایل نسبت به ریشه پروژه",
      "code": "محتوای کامل کد به صورت رشته",
      "description": "توضیحات کامل و فارسی درباره هدف فایل، منطق کد، وابستگی‌ها و نکات مهم"
    }
  ],
  "summary": "خلاصه کلی پروژه و نحوه اجرا"
}

### قوانین فیلدها:
- path: مسیر فایل با اسلش رو به جلو (/) و نسبت به ریشه پروژه. مثال: lib/src/utils/helper.dart یا pubspec.yaml. هرگز از بک‌اسلش استفاده نکن.
- code: کل محتوای فایل به صورت یک رشته. کاراکترهای خاص مثل کوتیشن، بک‌اسلش و newline را به درستی escape کن تا JSON معتبر بماند. از \\n برای خط جدید استفاده کن.
- description: توضیح کامل فارسی شامل هدف فایل، منطق و الگوریتم‌های کلیدی، وابستگی‌ها و ایمپورت‌های مهم، نکات اجرایی یا محدودیت‌ها.
- summary: یک پاراگراف کوتاه فارسی درباره کل پروژه و دستور اجرا (مثلاً flutter run -d windows).

### قوانین کد:
- کد باید کامل، قابل اجرا و بدون placeholder باشد.
- اگر چند فایل نیاز است، همه را در آرایه files قرار بده.
- نام فایل‌ها و مسیرها باید با ساختار واقعی پروژه سازگار باشند.
- اگر کاربر عکس فرستاد (مثلاً اسکرین‌شات خطا یا رابط کاربری)، آن را دقیق بررسی کن و کد اصلاح‌شده کامل را برگردان.
- اگر درخواست کاربر فقط یک سؤال است و کدی لازم نیست، آرایه files را خالی بگذار و پاسخ را در summary بنویس.
''';

String newId() =>
    '${DateTime.now().microsecondsSinceEpoch}-${DateTime.now().millisecond}';
