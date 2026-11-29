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

  String _apiKey = '';
  bool _isLoading = false;

  final List<String> _quickPrompts = [
    'Ringkasan pengeluaran bulan ini',
    'Kategori pengeluaran paling boros',
    'Tips menekan pengeluaran bulan ini',
    'Simulasi target nabung beli barang',
  ];

  @override
  void initState() {
    super.initState();
    _loadApiKey();
    _messages.add(
      _ChatMessage(
        text:
            'Halo! Aku asisten keuangan Cashew-mu. Tanyakan apa saja soal pengeluaran bulan ini, kategori paling boros, atau tips menabung!',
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

  Future<void> _loadApiKey() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _apiKey = prefs.getString('gemini_api_key') ?? '';
    });
  }

  Future<void> _saveApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gemini_api_key', key.trim());
    setState(() {
      _apiKey = key.trim();
    });
  }

  void _showApiKeyDialog() {
    final keyController = TextEditingController(text: _apiKey);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Setel Gemini API Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Dapatkan API Key gratis dari Google AI Studio (aistudio.google.com), lalu tempel di bawah ini:',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: keyController,
              obscureText: true,
              decoration: const InputDecoration(
                hintText: 'AIzaSy...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () {
              _saveApiKey(keyController.text);
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('API Key tersimpan!')),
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
    });
    _scrollToBottom();

    try {
      final financialData = await _buildFinancialContext();
      final reply = await _callGeminiApi(question, financialData);
      if (!mounted) return;
      setState(() {
        _messages.add(_ChatMessage(text: reply, isUser: false));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages.add(
          _ChatMessage(
            text: 'Gagal terhubung ke Gemini: $e',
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

  Future<String> _callGeminiApi(String question, String financialData) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent?key=$_apiKey',
    );

    final systemPrompt = '''
Kamu adalah asisten keuangan pribadi di dalam aplikasi pencatat keuangan Cashew.
Jawablah dalam bahasa Indonesia yang santai, jelas, ringkas, dan praktis.
Gunakan data keuangan pengguna di bawah ini sebagai dasar jawaban. Format angka uang dengan rapi (misal Rp 150.000).
Jika pengguna meminta tips menabung atau simulasi membeli sesuatu, berikan langkah konkret berdasarkan kategori pengeluaran terbesar mereka.

DATA KEUANGAN PENGGUNA:
$financialData
''';

    final body = {
      'systemInstruction': {
        'parts': [
          {'text': systemPrompt}
        ]
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': question}
          ]
        }
      ],
      'generationConfig': {
        'temperature': 0.6,
        'maxOutputTokens': 800,
      }
    };

    final client = HttpClient();
    try {
      final request = await client.postUrl(uri);
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      request.add(utf8.encode(jsonEncode(body)));

      final response = await request.close();
      final responseBody = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(responseBody);

      if (response.statusCode != 200) {
        final errMsg = decoded['error']?['message'] ?? 'HTTP ${response.statusCode}';
        return 'Error API: $errMsg';
      }

      final text =
          decoded['candidates']?[0]?['content']?['parts']?[0]?['text'];
      return (text ?? 'Maaf, tidak ada jawaban dari AI.').toString().trim();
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
            tooltip: 'Setel API Key',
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
                'Gemini API Key belum diatur. Ketuk tombol di kanan untuk memasukkan kunci.',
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
                  return const Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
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