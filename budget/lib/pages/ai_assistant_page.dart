import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AiAssistantPage extends StatefulWidget {
  const AiAssistantPage({Key? key}) : super(key: key);

  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<_ChatMessage> _messages = [];

  static const String _defaultModel = 'openrouter/free';

  String _apiKey = '';
  String _selectedModel = _defaultModel;
  bool _isLoading = false;
  String _loadingStatus = 'Sedang menganalisis...';

  final List<String> _quickPrompts = [
    'Ringkasan pengeluaran bulan ini',
    'Kategori pengeluaran paling boros',
    'Tips menekan pengeluaran bulan ini',
    'Simulasi target nabung beli barang',
  ];

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _messages.add(
      _ChatMessage(
        text:
            'Halo! Aku asisten keuangan Cashew-mu (via OpenRouter). Tanyakan apa saja soal pengeluaran bulan ini, kategori paling boros, atau tips menabung!',
        isUser: false,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _apiKey = prefs.getString('openrouter_api_key') ?? '';
      final savedModel = prefs.getString('openrouter_model') ?? '';
      _selectedModel = savedModel.isEmpty ? _defaultModel : savedModel;
    });
  }

  Future<void> _saveSettings(String key, String model) async {
    final prefs = await SharedPreferences.getInstance();
    final cleanKey = key.trim();
    final cleanModel = model.trim().isEmpty ? _defaultModel : model.trim();
    await prefs.setString('openrouter_api_key', cleanKey);
    await prefs.setString('openrouter_model', cleanModel);
    setState(() {
      _apiKey = cleanKey;
      _selectedModel = cleanModel;
    });
  }

  void _showApiKeyDialog() {
    final keyController = TextEditingController(text: _apiKey);
    final modelController = TextEditingController(text: _selectedModel);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pengaturan OpenRouter'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Tempel API Key dari OpenRouter (openrouter.ai > Keys):',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: keyController,
                obscureText: true,
                decoration: const InputDecoration(
                  hintText: 'sk-or-v1-...',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Model AI Gratis (default: openrouter/free):',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: modelController,
                decoration: const InputDecoration(
                  hintText: 'openrouter/free',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Tips: Gunakan openrouter/free agar otomatis memilih model gratis tercepat yang tersedia.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () {
              _saveSettings(keyController.text, modelController.text);
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Pengaturan OpenRouter tersimpan!')),
              );
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
  }

  /// Membaca ringkasan transaksi bulan berjalan langsung dari database SQLite Cashew
  Future<String> _buildFinancialContext() async {
    final now = DateTime.now();
    final allTransactions = await database.allTransactions;
    final allCategories =
        await database.getAllCategories(includeSubCategories: true);
    final allWallets = await database.getAllWallets();
    final activeGoals = await database.getAllObjectives(
      objectiveType: ObjectiveType.goal,
      isArchived: false,
    );

    final categoryMap = {
      for (final c in allCategories) c.categoryPk: c.name,
    };

    String currency = 'IDR';
    if (allWallets.isNotEmpty &&
        (allWallets.first.currency ?? '').trim().isNotEmpty) {
      currency = allWallets.first.currency!.toUpperCase();
    }

    // Filter transaksi bulan ini yang sudah dibayar, bukan koreksi saldo ("0"), dan bukan utang/piutang
    final monthTx = allTransactions.where((t) {
      final isThisMonth =
          t.dateCreated.year == now.year && t.dateCreated.month == now.month;
      final isNotCorrection = t.categoryFk != '0';
      final isNotLoan = t.objectiveLoanFk == null &&
          t.type != TransactionSpecialType.credit &&
          t.type != TransactionSpecialType.debt;
      return isThisMonth && t.paid && isNotCorrection && isNotLoan;
    }).toList();

    double totalIncome = 0;
    double totalExpense = 0;
    final Map<String, double> expenseByCategory = {};
    final List<Transaction> expenseList = [];

    for (final t in monthTx) {
      final absAmount = t.amount.abs();
      if (t.income) {
        totalIncome += absAmount;
      } else {
        totalExpense += absAmount;
        expenseList.add(t);
        final catName = categoryMap[t.categoryFk] ?? 'Lainnya';
        expenseByCategory[catName] =
            (expenseByCategory[catName] ?? 0) + absAmount;
      }
    }

    final sortedCategories = expenseByCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    expenseList.sort((a, b) => b.amount.abs().compareTo(a.amount.abs()));
    final topTransactions = expenseList.take(10).toList();

    final buffer = StringBuffer();
    buffer.writeln('Periode Data: Bulan ${now.month}/${now.year}');
    buffer.writeln('Mata Uang Utama: $currency');
    buffer.writeln('Total Pemasukan Bulan Ini: ${totalIncome.toStringAsFixed(0)}');
    buffer.writeln('Total Pengeluaran Bulan Ini: ${totalExpense.toStringAsFixed(0)}');
    buffer.writeln(
        'Selisih (Pemasukan - Pengeluaran): ${(totalIncome - totalExpense).toStringAsFixed(0)}');

    buffer.writeln('\nPengeluaran per Kategori (Terbesar ke Terkecil):');
    if (sortedCategories.isEmpty) {
      buffer.writeln('- Belum ada data pengeluaran bulan ini.');
    } else {
      for (final entry in sortedCategories) {
        final pct = totalExpense > 0
            ? (entry.value / totalExpense * 100).toStringAsFixed(1)
            : '0';
        buffer.writeln(
            '- ${entry.key}: ${entry.value.toStringAsFixed(0)} ($pct%)');
      }
    }

    if (topTransactions.isNotEmpty) {
      buffer.writeln('\n10 Transaksi Pengeluaran Terbesar Bulan Ini:');
      for (final t in topTransactions) {
        final catName = categoryMap[t.categoryFk] ?? 'Lainnya';
        final title = t.name.isEmpty ? catName : t.name;
        buffer.writeln(
            '- Tgl ${t.dateCreated.day}/${t.dateCreated.month}: $title [$catName] = ${t.amount.abs().toStringAsFixed(0)}');
      }
    }

    if (activeGoals.isNotEmpty) {
      buffer.writeln('\nTarget Tabungan (Goals) Aktif:');
      for (final g in activeGoals) {
        buffer.writeln('- ${g.name}: Target ${g.amount.toStringAsFixed(0)}');
      }
    }

    return buffer.toString();
  }

  Future<void> _sendMessage([String? presetText]) async {
    final question = (presetText ?? _controller.text).trim();
    if (question.isEmpty || _isLoading) return;

    if (_apiKey.isEmpty) {
      _showApiKeyDialog();
      return;
    }

    _controller.clear();
    setState(() {
      _messages.add(_ChatMessage(text: question, isUser: true));
      _isLoading = true;
      _loadingStatus = 'Sedang menganalisis...';
    });
    _scrollToBottom();

    try {
      final financialData = await _buildFinancialContext();
      final reply = await _callOpenRouterWithFallback(question, financialData);
      if (!mounted) return;
      setState(() {
        _messages.add(_ChatMessage(text: reply, isUser: false));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages.add(
          _ChatMessage(
            text:
                'Koneksi terputus saat menghubungi OpenRouter. Pastikan internet stabil lalu coba lagi.',
            isUser: false,
          ),
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
        _scrollToBottom();
      }
    }
  }

  Future<String> _callOpenRouterWithFallback(
      String question, String financialData) async {
    final models = <String>{
      _selectedModel,
      'openrouter/free',
      'meta-llama/llama-3.3-70b-instruct:free',
      'google/gemma-3-27b-it:free',
    }.toList();

    String lastError = 'Server sedang sibuk. Silakan coba beberapa saat lagi.';

    for (int i = 0; i < models.length; i++) {
      final model = models[i];
      try {
        final result = await _callOpenRouterApi(question, financialData, model);
        if (!result.isRetryable) {
          return result.message;
        }
        lastError = result.message;
        if (i < models.length - 1 && mounted) {
          setState(() {
            _loadingStatus = 'Mencoba jalur model gratis lainnya...';
          });
          await Future.delayed(const Duration(seconds: 1));
        }
      } on SocketException {
        return 'Tidak ada koneksi internet atau jaringan terputus. Coba periksa sinyalmu.';
      } on HttpException {
        lastError =
            'Koneksi ke server terputus di tengah jalan. Silakan kirim ulang pesanmu.';
      } on TimeoutException {
        lastError =
            'Waktu koneksi habis (timeout). Server sedang lambat, silakan coba lagi.';
      }
    }
    return lastError;
  }

  Future<_ApiResponse> _callOpenRouterApi(
      String question, String financialData, String model) async {
    final uri = Uri.parse('https://openrouter.ai/api/v1/chat/completions');

    final systemPrompt = '''
Kamu adalah asisten keuangan pribadi di dalam aplikasi pencatat keuangan Cashew.
Jawablah dalam bahasa Indonesia yang santai, jelas, ringkas, dan praktis.
Gunakan data keuangan pengguna di bawah ini sebagai dasar jawaban. Format angka uang dengan rapi (misal Rp 150.000).
Jika pengguna meminta tips menabung atau simulasi membeli sesuatu, berikan langkah konkret berdasarkan kategori pengeluaran terbesar mereka.

DATA KEUANGAN PENGGUNA:
$financialData
''';

    final body = {
      'model': model,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': question},
      ],
      'temperature': 0.6,
      'max_tokens': 800,
    };

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.postUrl(uri);
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_apiKey');
      request.headers.set('HTTP-Referer', 'https://github.com/cashew-app');
      request.headers.set('X-Title', 'Cashew AI Assistant');
      request.add(utf8.encode(jsonEncode(body)));

      final response =
          await request.close().timeout(const Duration(seconds: 35));
      final responseBody = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(responseBody);

      if (response.statusCode != 200) {
        final errMsg =
            (decoded['error']?['message'] ?? 'HTTP ${response.statusCode}')
                .toString();
        if (response.statusCode == 401) {
          return _ApiResponse(
            message:
                'OpenRouter API Key tidak valid. Ketuk ikon kunci di kanan atas untuk memeriksa ulang.',
            isRetryable: false,
          );
        }
        final isRetryable = response.statusCode == 429 ||
            response.statusCode == 404 ||
            response.statusCode >= 500;
        return _ApiResponse(
          message: 'Error OpenRouter ($model): $errMsg',
          isRetryable: isRetryable,
        );
      }

      final text = decoded['choices']?[0]?['message']?['content'];
      final cleanText = (text ?? '').toString().trim();
      if (cleanText.isEmpty) {
        return _ApiResponse(
          message: 'Model mengembalikan respons kosong.',
          isRetryable: true,
        );
      }
      return _ApiResponse(
        message: cleanText,
        isRetryable: false,
      );
    } finally {
      client.close();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Asisten AI Keuangan'),
        actions: [
          IconButton(
            tooltip: 'Pengaturan OpenRouter',
            icon: Icon(
              _apiKey.isEmpty ? Icons.key_off_rounded : Icons.key_rounded,
              color: _apiKey.isEmpty ? colorScheme.error : null,
            ),
            onPressed: _showApiKeyDialog,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_apiKey.isEmpty)
            MaterialBanner(
              content: const Text(
                'OpenRouter API Key belum diatur. Ketuk tombol di kanan untuk memasukkan kunci (sk-or-v1-...).',
                style: TextStyle(fontSize: 12),
              ),
              actions: [
                TextButton(
                  onPressed: _showApiKeyDialog,
                  child: const Text('Atur Key'),
                ),
              ],
            ),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(14),
              itemCount: _messages.length + (_isLoading ? 1 : 0),
              itemBuilder: (context, index) {
                if (_isLoading && index == _messages.length) {
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            _loadingStatus,
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                final msg = _messages[index];
                return Align(
                  alignment:
                      msg.isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.of(context).size.width * 0.82,
                    ),
                    decoration: BoxDecoration(
                      color: msg.isUser
                          ? colorScheme.primaryContainer
                          : colorScheme.surfaceVariant,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: SelectableText(
                      msg.text,
                      style: TextStyle(
                        color: msg.isUser
                            ? colorScheme.onPrimaryContainer
                            : colorScheme.onSurface,
                        fontSize: 14,
                        height: 1.4,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: _quickPrompts.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                return ActionChip(
                  label: Text(
                    _quickPrompts[index],
                    style: const TextStyle(fontSize: 12),
                  ),
                  onPressed:
                      _isLoading ? null : () => _sendMessage(_quickPrompts[index]),
                );
              },
            ),
          ),
          const SizedBox(height: 6),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendMessage(),
                      decoration: InputDecoration(
                        hintText: 'Tanya pengeluaran atau tips nabung...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _isLoading ? null : () => _sendMessage(),
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatMessage {
  final String text;
  final bool isUser;

  _ChatMessage({required this.text, required this.isUser});
}

class _ApiResponse {
  final String message;
  final bool isRetryable;

  _ApiResponse({required this.message, required this.isRetryable});
}