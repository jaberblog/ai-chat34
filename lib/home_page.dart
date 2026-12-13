import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

import 'models.dart';
import 'services.dart';
import 'settings_page.dart';

class _PendingImage {
  final Uint8List bytes;
  final String name;
  _PendingImage(this.bytes, this.name);
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final StorageService _storage = StorageService();
  final ApiService _api = ApiService();
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _inputFocusNode;

  AppSettings _settings = AppSettings();
  List<Conversation> _conversations = [];
  String? _selectedId;
  bool _ready = false;
  bool _loading = false;
  bool _cancelledByUser = false;
  final List<_PendingImage> _pendingImages = [];

  Conversation? get _current {
    for (final c in _conversations) {
      if (c.id == _selectedId) return c;
    }
    return _conversations.isEmpty ? null : _conversations.first;
  }

  @override
  void initState() {
    super.initState();
    _inputFocusNode = FocusNode(onKeyEvent: _handleKeyEvent);
    _load();
  }

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final settings = await SettingsStore.load();
    final conversations = await _storage.loadConversations();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _conversations = conversations;
      if (_conversations.isEmpty) {
        final conv = Conversation(id: newId(), title: 'گفتگوی جدید');
        _conversations = [conv];
      }
      _selectedId = _conversations.first.id;
      _ready = true;
    });
    _scrollToBottom(jump: true);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;

    // Enter = ارسال ، Shift+Enter = خط جدید
    if ((event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !keyboard.isShiftPressed) {
      _send();
      return KeyEventResult.handled;
    }

    // Ctrl+V : اگر عکس در کلیپ‌بورد بود پیوست کن
    // (ignored برمی‌گردانیم تا پیست متن هم کار کند)
    if (event.logicalKey == LogicalKeyboardKey.keyV &&
        (keyboard.isControlPressed || keyboard.isMetaPressed)) {
      _tryPasteImage();
      return KeyEventResult.ignored;
    }

    return KeyEventResult.ignored;
  }

  void _scrollToBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (jump) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _persist() => _storage.saveConversations(_conversations);

  void _sortConversations() {
    _conversations.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  void _newConversation() {
    final conv = Conversation(id: newId(), title: 'گفتگوی جدید');
    setState(() {
      _conversations.insert(0, conv);
      _selectedId = conv.id;
      _pendingImages.clear();
      _inputController.clear();
    });
    _persist();
    _inputFocusNode.requestFocus();
  }

  Future<void> _deleteConversation(Conversation conv) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف گفتگو'),
        content: Text('گفتگوی «${conv.title}» حذف شود؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _conversations.removeWhere((c) => c.id == conv.id);
      if (_conversations.isEmpty) {
        final fresh = Conversation(id: newId(), title: 'گفتگوی جدید');
        _conversations = [fresh];
      }
      if (_selectedId == conv.id) {
        _selectedId = _conversations.first.id;
      }
    });
    _persist();
  }

  Future<void> _renameConversation(Conversation conv) async {
    final controller = TextEditingController(text: conv.title);
    final newTitle = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تغییر نام گفتگو'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'نام گفتگو'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('ذخیره'),
          ),
        ],
      ),
    );
    if (newTitle != null && newTitle.trim().isNotEmpty) {
      setState(() => conv.title = newTitle.trim());
      _persist();
    }
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          settings: _settings,
          onSave: (settings) {
            setState(() => _settings = settings);
            SettingsStore.save(settings);
          },
        ),
      ),
    );
  }

  Future<void> _pickImages() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final added = <_PendingImage>[];
    for (final file in files) {
      try {
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) {
          added.add(_PendingImage(bytes, file.name));
        }
      } catch (_) {
        // خواندن این فایل ناموفق بود؛ بقیه را ادامه بده
      }
    }
    if (added.isNotEmpty && mounted) {
      setState(() => _pendingImages.addAll(added));
      _inputFocusNode.requestFocus();
    }
  }

  Future<void> _tryPasteImage({bool showMessage = false}) async {
    try {
      final bytes = await Pasteboard.image;
      if (bytes != null && bytes.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _pendingImages.add(_PendingImage(bytes, 'pasted-image.png'));
        });
        if (showMessage) _showSnack('عکس از کلیپ‌بورد پیوست شد.');
      } else if (showMessage) {
        _showSnack('عکسی در کلیپ‌بورد نیست. اول یک عکس یا اسکرین‌شات کپی کن.');
      }
    } catch (_) {
      if (showMessage) _showSnack('خواندن عکس از کلیپ‌بورد ناموفق بود.');
    }
  }

  void _showSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _copyText(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    _showSnack('$label کپی شد.');
  }

  Future<void> _send() async {
    if (_loading) return;
    final conv = _current;
    if (conv == null) return;

    final text = _inputController.text.trim();
    if (text.isEmpty && _pendingImages.isEmpty) return;

    if (!_settings.isConfigured) {
      _showSnack('اول از تنظیمات، آدرس API و مدل را مشخص کن.');
      _openSettings();
      return;
    }

    final imagePaths = <String>[];
    for (final image in _pendingImages) {
      imagePaths.add(await _storage.saveImage(image.bytes));
    }

    final userMessage = ChatMessage(
      id: newId(),
      role: 'user',
      text: text,
      imagePaths: imagePaths,
    );

    setState(() {
      conv.messages.add(userMessage);
      if (conv.messages.where((m) => m.isUser).length == 1) {
        conv.title = text.isEmpty
            ? 'اصلاح کد با عکس'
            : (text.length > 42 ? '${text.substring(0, 42)}…' : text);
      }
      conv.updatedAt = DateTime.now();
      _sortConversations();
      _inputController.clear();
      _pendingImages.clear();
    });
    _persist();
    _scrollToBottom();

    await _requestAi(conv);
  }

  Future<void> _requestAi(Conversation conv) async {
    setState(() {
      _loading = true;
      _cancelledByUser = false;
    });
    _scrollToBottom();

    try {
      final apiMessages = await buildApiMessages(conv, _settings);
      final raw = await _api.chat(_settings, apiMessages);
      final parsed = parseAiResponse(raw);
      if (!mounted) return;
      setState(() {
        conv.messages.add(
          ChatMessage(
            id: newId(),
            role: 'assistant',
            summary: parsed.summary,
            files: parsed.files,
            rawResponse: raw,
          ),
        );
        conv.updatedAt = DateTime.now();
        _sortConversations();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        conv.messages.add(
          ChatMessage(
            id: newId(),
            role: 'error',
            text: _cancelledByUser ? 'درخواست توسط تو لغو شد.' : e.toString(),
          ),
        );
        conv.updatedAt = DateTime.now();
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        _persist();
        _scrollToBottom();
        _inputFocusNode.requestFocus();
      }
    }
  }

  void _retry(Conversation conv) {
    if (_loading) return;
    setState(() {
      while (conv.messages.isNotEmpty && conv.messages.last.isError) {
        conv.messages.removeLast();
      }
    });
    _requestAi(conv);
  }

  void _cancelRequest() {
    _cancelledByUser = true;
    _api.cancel();
  }

  Future<void> _downloadZip(ChatMessage message) async {
    if (!message.hasFiles) return;
    try {
      final bytes = ZipService.buildZip(message);
      final title = _current?.title ?? 'ai-code';
      final safeName = title
          .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
          .trim()
          .replaceAll(' ', '_');
      final fileName = '${safeName.isEmpty ? 'ai-code' : safeName}.zip';

      final output = await FilePicker.saveFile(
        dialogTitle: 'ذخیره فایل ZIP کدها',
        fileName: fileName,
        mimeType: 'application/zip',
        // ignore: deprecated_member_use
        allowedExtensions: ['zip'],
        bytes: bytes,
      );
      if (output == null) return; // کاربر انصراف داد

      String savedPath;
      try {
        savedPath = output.toFilePath();
      } catch (_) {
        savedPath = output.toString();
      }
      _showSnack('فایل ZIP ذخیره شد: $savedPath');
    } catch (e) {
      _showSnack('ساخت یا ذخیره ZIP ناموفق بود: $e');
    }
  }

  String _formatDate(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}/${two(d.month)}/${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final conv = _current!;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: Row(
        children: [
          // ---------------- سایدبار گفتگوها ----------------
          Container(
            width: 280,
            color: colorScheme.surfaceContainerLow,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 20, 16, 4),
                  child: Text(
                    'AI Code Chat',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Text('چت برنامه‌نویسی با خروجی ZIP'),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: FilledButton.icon(
                    onPressed: _loading ? null : _newConversation,
                    icon: const Icon(Icons.add),
                    label: const Text('گفتگوی جدید'),
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView.builder(
                    itemCount: _conversations.length,
                    itemBuilder: (context, index) {
                      final c = _conversations[index];
                      final selected = c.id == _selectedId;
                      return ListTile(
                        selected: selected,
                        leading: const Icon(Icons.chat_bubble_outline),
                        title: Text(
                          c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${c.messages.length} پیام • ${_formatDate(c.updatedAt)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: PopupMenuButton<String>(
                          onSelected: (value) {
                            if (value == 'rename') _renameConversation(c);
                            if (value == 'delete') _deleteConversation(c);
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'rename',
                              child: Text('تغییر نام'),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text('حذف گفتگو'),
                            ),
                          ],
                        ),
                        onTap: () {
                          setState(() => _selectedId = c.id);
                          _scrollToBottom(jump: true);
                        },
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.settings),
                  title: const Text('تنظیمات API و مدل'),
                  subtitle: Text(
                    _settings.model.isEmpty
                        ? 'مدلی انتخاب نشده'
                        : _settings.model,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: _openSettings,
                ),
              ],
            ),
          ),
          const VerticalDivider(width: 1),

          // ---------------- بخش اصلی چت ----------------
          Expanded(
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          conv.title,
                          style: Theme.of(context).textTheme.titleLarge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_settings.model.isNotEmpty)
                        Chip(
                          avatar: const Icon(
                            Icons.smart_toy_outlined,
                            size: 18,
                          ),
                          label: Text(_settings.model),
                        ),
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        onPressed: conv.lastAssistantWithFiles == null
                            ? null
                            : () => _downloadZip(conv.lastAssistantWithFiles!),
                        icon: const Icon(Icons.folder_zip_outlined),
                        label: const Text('دانلود ZIP آخرین کد'),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                if (!_settings.isConfigured)
                  MaterialBanner(
                    content: const Text(
                      'هنوز API و مدل تنظیم نشده است. از تنظیمات آدرس API، '
                      'کلید و مدل را وارد کن.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: _openSettings,
                        child: const Text('رفتن به تنظیمات'),
                      ),
                    ],
                  ),
                Expanded(
                  child: conv.messages.isEmpty && !_loading
                      ? _buildEmptyState()
                      : ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.all(16),
                          itemCount: conv.messages.length + (_loading ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index >= conv.messages.length) {
                              return _buildLoadingBubble();
                            }
                            final message = conv.messages[index];
                            if (message.isUser) {
                              return _UserBubble(
                                message: message,
                                onImageTap: _showImageDialog,
                              );
                            }
                            if (message.isError) {
                              return _ErrorBubble(
                                message: message,
                                onRetry: _loading ? null : () => _retry(conv),
                              );
                            }
                            return _AssistantBubble(
                              message: message,
                              onDownloadZip: () => _downloadZip(message),
                              onCopy: _copyText,
                            );
                          },
                        ),
                ),
                _buildInputArea(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final suggestions = [
      'یک اپ فلاتر ویندوزی برای مدیریت کارها با ذخیره‌سازی محلی بساز',
      'یک اسکریپت پایتون برای مرتب‌سازی فایل‌های پوشه دانلود بنویس',
      'این عکس خطا را بررسی کن و کد اصلاح‌شده کامل را بده',
      'یک API ساده با Node.js و Express برای ثبت‌نام و ورود بساز',
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.code, size: 64),
            const SizedBox(height: 16),
            Text(
              'چه کدی برایت بسازم؟',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            const Text(
              'درخواستت را بنویس یا عکس خطا را پیست کن (Ctrl+V). '
              'خروجی کد به صورت فایل ZIP قابل دانلود است.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: suggestions
                  .map(
                    (s) => ActionChip(
                      label: Text(s),
                      onPressed: () {
                        _inputController.text = s;
                        _inputFocusNode.requestFocus();
                      },
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingBubble() {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              const Text('هوش مصنوعی در حال تولید کد است...'),
              const SizedBox(width: 12),
              TextButton(onPressed: _cancelRequest, child: const Text('لغو')),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInputArea() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_pendingImages.isNotEmpty) ...[
            SizedBox(
              height: 84,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _pendingImages.length,
                itemBuilder: (context, index) {
                  final image = _pendingImages[index];
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(
                            image.bytes,
                            width: 96,
                            height: 84,
                            fit: BoxFit.cover,
                          ),
                        ),
                        PositionedDirectional(
                          top: 2,
                          end: 2,
                          child: IconButton.filled(
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                setState(() => _pendingImages.removeAt(index)),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                tooltip: 'افزودن عکس از گالری/فایل',
                icon: const Icon(Icons.image_outlined),
                onPressed: _loading ? null : _pickImages,
              ),
              IconButton(
                tooltip: 'پیست عکس از کلیپ‌بورد',
                icon: const Icon(Icons.content_paste),
                onPressed: _loading
                    ? null
                    : () => _tryPasteImage(showMessage: true),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: TextField(
                  controller: _inputController,
                  focusNode: _inputFocusNode,
                  minLines: 1,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  decoration: const InputDecoration(
                    hintText: 'درخواست کد را بنویس... (Enter ارسال، Shift+Enter خط جدید، Ctrl+V پیست عکس)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _loading ? _cancelRequest : _send,
                icon: Icon(_loading ? Icons.stop : Icons.send),
                label: Text(_loading ? 'لغو' : 'ارسال'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'مصرف توکن کم: فقط ${_settings.maxHistoryMessages} پیام آخر ارسال '
            'می‌شود و کد/عکس قدیمی دوباره فرستاده نمی‌شود.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  void _showImageDialog(String path) {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        child: Stack(
          children: [
            InteractiveViewer(
              child: Image.file(
                File(path),
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Padding(
                  padding: EdgeInsets.all(32),
                  child: Text('عکس پیدا نشد.'),
                ),
              ),
            ),
            PositionedDirectional(
              top: 8,
              end: 8,
              child: IconButton.filled(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// حباب پیام کاربر
// ---------------------------------------------------------------------------
class _UserBubble extends StatelessWidget {
  final ChatMessage message;
  final ValueChanged<String> onImageTap;

  const _UserBubble({required this.message, required this.onImageTap});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Card(
          color: colorScheme.primaryContainer,
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (message.imagePaths.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: message.imagePaths.map((path) {
                      return InkWell(
                        onTap: () => onImageTap(path),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.file(
                            File(path),
                            width: 180,
                            height: 130,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                              width: 180,
                              height: 130,
                              color: colorScheme.surfaceContainerHighest,
                              child: const Icon(Icons.broken_image_outlined),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                ],
                if (message.text.isNotEmpty) SelectableText(message.text),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// حباب خطا
// ---------------------------------------------------------------------------
class _ErrorBubble extends StatelessWidget {
  final ChatMessage message;
  final VoidCallback? onRetry;

  const _ErrorBubble({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Card(
          color: colorScheme.errorContainer,
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.error_outline, color: colorScheme.error),
                    const SizedBox(width: 8),
                    const Text(
                      'خطا',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SelectableText(message.text),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('تلاش مجدد'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// حباب پاسخ دستیار (خلاصه + فایل‌ها + ZIP)
// ---------------------------------------------------------------------------
class _AssistantBubble extends StatelessWidget {
  final ChatMessage message;
  final VoidCallback onDownloadZip;
  final Future<void> Function(String text, String label) onCopy;

  const _AssistantBubble({
    required this.message,
    required this.onDownloadZip,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Card(
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.smart_toy_outlined),
                    const SizedBox(width: 8),
                    const Text(
                      'پاسخ هوش مصنوعی',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    if (message.hasFiles)
                      FilledButton.icon(
                        onPressed: onDownloadZip,
                        icon: const Icon(Icons.folder_zip_outlined),
                        label: Text(
                          'دانلود ZIP (${message.files.length} فایل)',
                        ),
                      ),
                  ],
                ),
                if (message.summary.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  SelectableText(message.summary),
                ],
                if (message.hasFiles) ...[
                  const SizedBox(height: 12),
                  ...message.files.map(
                    (file) => _FileTile(file: file, onCopy: onCopy),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    if (message.summary.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => onCopy(message.summary, 'خلاصه'),
                        icon: const Icon(Icons.copy, size: 18),
                        label: const Text('کپی خلاصه'),
                      ),
                    if (message.rawResponse.isNotEmpty)
                      TextButton.icon(
                        onPressed: () =>
                            onCopy(message.rawResponse, 'JSON خام'),
                        icon: const Icon(Icons.data_object, size: 18),
                        label: const Text('کپی JSON خام'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FileTile extends StatelessWidget {
  final AiFile file;
  final Future<void> Function(String text, String label) onCopy;

  const _FileTile({required this.file, required this.onCopy});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
        leading: const Icon(Icons.insert_drive_file_outlined),
        title: Directionality(
          textDirection: TextDirection.ltr,
          child: Text(
            file.path,
            textAlign: TextAlign.left,
            style: const TextStyle(
              fontFamily: 'Consolas',
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        subtitle: file.description.isEmpty
            ? null
            : Text(
                file.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (file.description.isNotEmpty) ...[
                  SelectableText(file.description),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    Text(
                      '${file.code.split('\n').length} خط کد',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => onCopy(file.code, 'کد ${file.path}'),
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('کپی کد'),
                    ),
                  ],
                ),
                Container(
                  constraints: const BoxConstraints(maxHeight: 380),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SelectableText(
                          file.code,
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontFamilyFallback: ['Courier New', 'monospace'],
                            fontSize: 13,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
