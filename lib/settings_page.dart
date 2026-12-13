import 'package:flutter/material.dart';

import 'models.dart';
import 'services.dart';

class SettingsPage extends StatefulWidget {
  final AppSettings settings;
  final ValueChanged<AppSettings> onSave;

  const SettingsPage({super.key, required this.settings, required this.onSave});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;
  late final TextEditingController _promptController;

  List<String> _models = [];
  bool _loadingModels = false;
  bool _showApiKey = false;
  late int _maxHistory;
  late bool _includeLastCode;
  late bool _forceJson;

  static const Map<String, String> _presets = {
    'OpenAI': 'https://api.openai.com/v1',
    'OpenRouter': 'https://openrouter.ai/api/v1',
    'Groq': 'https://api.groq.com/openai/v1',
    'DeepSeek': 'https://api.deepseek.com/v1',
    'Together': 'https://api.together.xyz/v1',
    'LM Studio (لوکال)': 'http://localhost:1234/v1',
    'Ollama (لوکال)': 'http://localhost:11434/v1',
  };

  @override
  void initState() {
    super.initState();
    final s = widget.settings;
    _baseUrlController = TextEditingController(text: s.baseUrl);
    _apiKeyController = TextEditingController(text: s.apiKey);
    _modelController = TextEditingController(text: s.model);
    _promptController = TextEditingController(text: s.systemPrompt);
    _maxHistory = s.maxHistoryMessages;
    _includeLastCode = s.includeLastCode;
    _forceJson = s.forceJson;
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  AppSettings _collect() {
    return AppSettings(
      baseUrl: ApiService.normalizeBaseUrl(_baseUrlController.text),
      apiKey: _apiKeyController.text.trim(),
      model: _modelController.text.trim(),
      systemPrompt: _promptController.text.trim().isEmpty
          ? defaultSystemPrompt
          : _promptController.text,
      maxHistoryMessages: _maxHistory,
      includeLastCode: _includeLastCode,
      forceJson: _forceJson,
    );
  }

  Future<void> _fetchModels() async {
    setState(() => _loadingModels = true);
    try {
      final models = await ApiService().fetchModels(_collect());
      if (!mounted) return;
      setState(() {
        _models = models;
        if (_modelController.text.trim().isEmpty && models.isNotEmpty) {
          _modelController.text = models.first;
        }
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${models.length} مدل پیدا شد.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  void _save() {
    final settings = _collect();
    widget.onSave(settings);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('تنظیمات ذخیره شد.')));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final selectedModel = _models.contains(_modelController.text.trim())
        ? _modelController.text.trim()
        : null;

    return Scaffold(
      appBar: AppBar(title: const Text('تنظیمات API و مدل')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'هر API سازگار با OpenAI کار می‌کند (OpenAI، OpenRouter، Groq، '
            'DeepSeek، LM Studio، Ollama و...). کلید API فقط روی همین '
            'کامپیوتر ذخیره می‌شود.',
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _presets.entries.map((entry) {
              return ChoiceChip(
                label: Text(entry.key),
                selected:
                    ApiService.normalizeBaseUrl(_baseUrlController.text) ==
                    entry.value,
                onSelected: (_) {
                  setState(() {
                    _baseUrlController.text = entry.value;
                    _models = [];
                  });
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              controller: _baseUrlController,
              decoration: const InputDecoration(
                labelText: 'Base URL (آدرس API)',
                hintText: 'https://api.openai.com/v1',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.link),
              ),
              onChanged: (_) => setState(() => _models = []),
            ),
          ),
          const SizedBox(height: 16),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              controller: _apiKeyController,
              obscureText: !_showApiKey,
              decoration: InputDecoration(
                labelText: 'API Key',
                hintText: 'sk-...',
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.key),
                suffixIcon: IconButton(
                  icon: Icon(
                    _showApiKey ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () => setState(() => _showApiKey = !_showApiKey),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: _modelController,
                    decoration: const InputDecoration(
                      labelText: 'Model (نام مدل)',
                      hintText: 'gpt-4o / claude-sonnet-4 / ...',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.smart_toy_outlined),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonalIcon(
                onPressed: _loadingModels ? null : _fetchModels,
                icon: _loadingModels
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: const Text('دریافت لیست مدل‌ها'),
              ),
            ],
          ),
          if (_models.isNotEmpty) ...[
            const SizedBox(height: 16),
            Directionality(
              textDirection: TextDirection.ltr,
              child: InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'انتخاب مدل از لیست',
                  border: OutlineInputBorder(),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: selectedModel,
                    isExpanded: true,
                    hint: const Text('Select a model'),
                    items: _models
                        .map(
                          (m) => DropdownMenuItem(
                            value: m,
                            child: Text(m, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _modelController.text = value);
                      }
                    },
                  ),
                ),
              ),
            ),
          ],
          const Divider(height: 40),
          Text(
            'حداکثر پیام‌های تاریخچه ارسالی: $_maxHistory پیام',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Text(
            'عدد کمتر یعنی توکن کمتر. کد کامل پاسخ‌های قدیمی و عکس‌های '
            'قدیمی هیچ‌وقت دوباره ارسال نمی‌شوند.',
          ),
          Slider(
            value: _maxHistory.toDouble(),
            min: 2,
            max: 30,
            divisions: 28,
            label: '$_maxHistory',
            onChanged: (v) => setState(() => _maxHistory = v.round()),
          ),
          SwitchListTile(
            title: const Text('ارسال کد کامل آخرین پاسخ'),
            subtitle: const Text(
              'برای ویرایش و اصلاح کد قبلی لازم است؛ کمی توکن بیشتر مصرف می‌کند.',
            ),
            value: _includeLastCode,
            onChanged: (v) => setState(() => _includeLastCode = v),
          ),
          SwitchListTile(
            title: const Text('اجبار خروجی JSON (response_format)'),
            subtitle: const Text(
              'فقط اگر API تو از json_object پشتیبانی می‌کند فعال کن؛ '
              'در غیر این صورت خطا می‌گیری.',
            ),
            value: _forceJson,
            onChanged: (v) => setState(() => _forceJson = v),
          ),
          const Divider(height: 40),
          Row(
            children: [
              Expanded(
                child: Text(
                  'پرامپت سیستم',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                onPressed: () => setState(
                  () => _promptController.text = defaultSystemPrompt,
                ),
                icon: const Icon(Icons.restart_alt),
                label: const Text('بازگردانی پیش‌فرض'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _promptController,
            maxLines: 14,
            minLines: 6,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: 'پرامپت سیستم...',
            ),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.save),
            label: const Text('ذخیره تنظیمات'),
          ),
        ],
      ),
    );
  }
}
