import 'package:flutter/material.dart';
import '../../helpers/database_helper.dart';
import '../../models/daily_report.dart';
import '../../models/feed_consumption.dart';
import 'package:shamsi_date/shamsi_date.dart';
import '../../widgets/numeric_text_form_field.dart';
import '../../services/feed_consumption_analytics.dart';
import '../../models/feed.dart';

class FeedFormEntry {
  String feedType;
  final TextEditingController bagCountController;
  double calculatedWeight;

  FeedFormEntry({
    required this.feedType,
    required this.bagCountController,
    this.calculatedWeight = 0.0,
  });
}

class AddDailyReportScreen extends StatefulWidget {
  final int cycleId;
  final DailyReport? report;
  final DateTime? initialDate;

  const AddDailyReportScreen({
    super.key,
    required this.cycleId,
    this.report,
    this.initialDate,
  });

  @override
  State<AddDailyReportScreen> createState() => _AddDailyReportScreenState();
}

class _AddDailyReportScreenState extends State<AddDailyReportScreen> {
  final _formKey = GlobalKey<FormState>();
  final _mortalityController = TextEditingController();
  final _medicineController = TextEditingController();
  final _notesController = TextEditingController();

  List<FeedFormEntry> _feedEntries = [];
  List<String> _feedTypes = [];
  bool _isSaving = false;
  bool get _isEditing => widget.report != null;

  List<Feed>? _allFeeds;
  late FeedConsumptionAnalytics _analytics;
  int? _remainingFlock;
  DateTime? _selectedReportDate;

  @override
  void initState() {
    super.initState();
    _analytics = FeedConsumptionAnalytics(feeds: [], dailyReports: []);
    _selectedReportDate = widget.initialDate ?? Jalali.now().toDateTime();
    _loadData();
  }

  Future<void> _loadData() async {
  final allFeedsData = await DatabaseHelper.instance.getFeedsByCycleId(widget.cycleId);
  final reportsData = await DatabaseHelper.instance.getAllReportsForCycle(widget.cycleId);

  if (!mounted) return;

  _allFeeds = allFeedsData;
  _analytics = FeedConsumptionAnalytics(feeds: _allFeeds!, dailyReports: reportsData);

  // --- تغییر در این بخش ---
  // فقط دان‌هایی را انتخاب می‌کنیم که موجودی کیسه آن‌ها بیشتر از صفر است
  _feedTypes = _allFeeds!
    .where((f) => (f.remainingBags ?? 0) > 0) // فقط دان‌های موجود
    .map((f) => f.name.trim())
    .toSet()
    .toList();

  // -----------------------

  if (_isEditing) {
    final report = widget.report!;
    // در حالت ویرایش، ممکن است دانی قبلاً ثبت شده باشد که الان موجودی‌اش تمام شده
    // پس باید نام دان‌های مصرف شده در این گزارش را هم به لیست انواع دان اضافه کنیم 
    // تا در Dropdown نمایش داده شوند و خطا ندهد
    for (var consumed in report.feedConsumed) {
  if (!_feedTypes.contains(consumed.feedType.trim())) {
    _feedTypes.add(consumed.feedType.trim());
  }
}

    _mortalityController.text = _formatNumber(report.mortality);
    _medicineController.text = report.medicine ?? '';
    _notesController.text = report.notes ?? '';
    _feedEntries = report.feedConsumed.map((consumedFeed) {
      return FeedFormEntry(
        feedType: consumedFeed.feedType,
        bagCountController: TextEditingController(text: _formatNumber(consumedFeed.bagCount)),
        calculatedWeight: consumedFeed.quantity,
      );
    }).toList();
    _selectedReportDate = DateTime.parse(report.reportDate);
  } else {
    _mortalityController.text = '0';
    // فقط اگر دان موجود داشتیم، ردیف اول را اضافه کن
    if (_feedTypes.isNotEmpty) {
      _addFeedEntry();
    }
  }

  await _loadRemainingFlock();
  setState(() {});
}

  Future<void> _loadRemainingFlock() async {
    final remaining = await DatabaseHelper.instance.getRemainingFlock(widget.cycleId);
    if (mounted) setState(() => _remainingFlock = remaining);
  }

  String _formatNumber(num? number) {
    if (number == null) return '';
    if (number.truncateToDouble() == number) {
      return number.toInt().toString();
    } else {
      return number.toStringAsFixed(2);
    }
  }

  void _addFeedEntry({String initialBagCount = '0'}) {
    if (_feedTypes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ابتدا باید از بخش هزینه‌ها، دان به انبار اضافه کنید.'), backgroundColor: Colors.red),
      );
      return;
    }
    setState(() {
      _feedEntries.add(
        FeedFormEntry(
          feedType: _feedTypes[0],
          bagCountController: TextEditingController(text: initialBagCount),
        ),
      );
    });
    _updateCalculatedWeight(_feedEntries.length - 1);
  }

  void _removeFeedEntry(int index) {
    if (_feedEntries.length > 1) {
      setState(() {
        _feedEntries[index].bagCountController.dispose();
        _feedEntries.removeAt(index);
      });
      _updateCalculatedWeight(0);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('حداقل یک ردیف برای دان مصرفی لازم است.'), backgroundColor: Colors.orange),
      );
    }
  }

  void _updateCalculatedWeight(int index) {
    if (index < 0 || index >= _feedEntries.length) return;
    final inventory = _getInventoryBeforeCurrentReport();
    final weights = <double>[];
    for (var entryIndex = 0; entryIndex < _feedEntries.length; entryIndex++) {
      final entry = _feedEntries[entryIndex];
      final text = entry.bagCountController.text.replaceAll(RegExp(r'[^0-9]'), '');
      final bags = int.tryParse(text) ?? 0;
      weights.add(_takeFeedBags(inventory, entry.feedType, bags));
    }
    setState(() {
      for (var entryIndex = 0; entryIndex < _feedEntries.length; entryIndex++) {
        _feedEntries[entryIndex].calculatedWeight =
            double.parse(weights[entryIndex].toStringAsFixed(2));
      }
    });
  }

  List<Feed> _getInventoryBeforeCurrentReport() {
    final inventory = _allFeeds!
        .map(
          (feed) => Feed(
            id: feed.id,
            expenseId: feed.expenseId,
            name: feed.name,
            quantity: feed.quantity,
            bagCount: feed.bagCount,
            remainingBags: feed.bagCount,
          ),
        )
        .toList();
    final targetDate = _selectedReportDate!.toIso8601String().substring(0, 10);
    final previousReports = _analytics.dailyReports.where((report) {
      if (_isEditing && report.id == widget.report!.id) return false;
      if (report.reportDate != targetDate) {
        return report.reportDate.compareTo(targetDate) < 0;
      }
      return !_isEditing || report.id! < widget.report!.id!;
    }).toList()
      ..sort((a, b) {
        final dateOrder = a.reportDate.compareTo(b.reportDate);
        if (dateOrder != 0) return dateOrder;
        return a.id!.compareTo(b.id!);
      });

    for (final report in previousReports) {
      for (final consumption in report.feedConsumed) {
        _takeFeedBags(inventory, consumption.feedType, consumption.bagCount);
      }
    }
    return inventory;
  }

  double _takeFeedBags(List<Feed> inventory, String feedType, int requestedBags) {
    var bagsToTake = requestedBags;
    var weight = 0.0;
    for (final batch in inventory) {
      if (bagsToTake <= 0) break;
      if (batch.name.trim() != feedType.trim()) continue;
      final available = batch.remainingBags ?? 0;
      if (available <= 0) continue;

      final bagsTaken = bagsToTake < available ? bagsToTake : available;
      final batchBagCount = batch.bagCount ?? 0;
      if (batchBagCount <= 0) continue;
      weight += bagsTaken * (batch.quantity ?? 0) / batchBagCount;
      batch.remainingBags = available - bagsTaken;
      bagsToTake -= bagsTaken;
    }
    return weight;
  }

  Future<bool> _checkInventory() async {
    final requestedByType = <String, int>{};
    for (final entry in _feedEntries) {
      final bags = int.tryParse(
            entry.bagCountController.text.replaceAll(',', ''),
          ) ??
          0;
      final feedType = entry.feedType.trim();
      requestedByType.update(
        feedType,
        (value) => value + bags,
        ifAbsent: () => bags,
      );
    }

    final availableByType = <String, int>{};
    for (final feed in _allFeeds!) {
      final feedType = feed.name.trim();
      final remaining = feed.remainingBags ?? 0;
      availableByType.update(
        feedType,
        (value) => value + remaining,
        ifAbsent: () => remaining,
      );
    }
    if (_isEditing) {
      for (final oldConsumption in widget.report!.feedConsumed) {
        final feedType = oldConsumption.feedType.trim();
        availableByType.update(
          feedType,
          (value) => value + oldConsumption.bagCount,
          ifAbsent: () => oldConsumption.bagCount,
        );
      }
    }

    for (final request in requestedByType.entries) {
      final available = availableByType[request.key] ?? 0;
      if (available < request.value) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'موجودی کافی برای "${request.key}" وجود ندارد. '
              'درخواست: ${request.value} کیسه، موجودی: $available کیسه',
            ),
            backgroundColor: Colors.red,
          ),
        );
        return false;
      }
    }
    return true;
  }

  List<int> _getRemainingBagsAfterEntries() {
    final remainingByType = <String, int>{};
    for (final feed in _allFeeds!) {
      final feedType = feed.name.trim();
      final remaining = feed.remainingBags ?? 0;
      remainingByType.update(
        feedType,
        (value) => value + remaining,
        ifAbsent: () => remaining,
      );
    }

    if (_isEditing) {
      for (final consumption in widget.report!.feedConsumed) {
        final feedType = consumption.feedType.trim();
        remainingByType.update(
          feedType,
          (value) => value + consumption.bagCount,
          ifAbsent: () => consumption.bagCount,
        );
      }
    }

    final remainingAfterEntries = <int>[];
    for (final entry in _feedEntries) {
      final feedType = entry.feedType.trim();
      final bags = int.tryParse(
            entry.bagCountController.text.replaceAll(',', ''),
          ) ??
          0;
      final remaining = (remainingByType[feedType] ?? 0) - bags;
      remainingByType[feedType] = remaining;
      remainingAfterEntries.add(remaining);
    }
    return remainingAfterEntries;
  }

  Future<void> _saveForm() async {
    if (!_formKey.currentState!.validate()) return;
    if (!await _checkInventory()) return;

    final feedsToSave = _feedEntries
        .map((entry) {
          final bagCount = int.tryParse(entry.bagCountController.text.replaceAll(',', '')) ?? 0;
          return FeedConsumption(
            reportId: 0,
            feedType: entry.feedType,
            bagCount: bagCount,
            quantity: entry.calculatedWeight,
          );
        })
        .where((feed) => feed.bagCount > 0)
        .toList();

    if (feedsToSave.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لطفاً حداقل یک کیسه دان مصرفی ثبت کنید.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final newMortality = int.tryParse(_mortalityController.text.replaceAll(',', '')) ?? 0;



final remainingFlock =
    await DatabaseHelper.instance.getRemainingFlock(widget.cycleId);

final adjustedFlock = _isEditing
    ? remainingFlock + (widget.report?.mortality ?? 0)
    : remainingFlock;

if (newMortality > adjustedFlock) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        'خطا: تعداد تلفات ($newMortality) نمی‌تواند بیشتر از موجودی گله ($adjustedFlock) باشد.',
      ),
      backgroundColor: Colors.red,
    ),
  );
  return;
}


    setState(() => _isSaving = true);

    try {
      if (_isEditing) {
        final updatedReport = DailyReport(
          id: widget.report!.id,
          cycleId: widget.cycleId,
          reportDate: widget.report!.reportDate,
          mortality: newMortality,
          medicine: _medicineController.text,
          notes: _notesController.text,
        );
        await DatabaseHelper.instance.updateDailyReport(updatedReport, feedsToSave);
      } else {
        final newReport = DailyReport(
          cycleId: widget.cycleId,
          reportDate: _selectedReportDate!.toIso8601String().substring(0, 10),
          mortality: newMortality,
          medicine: _medicineController.text,
          notes: _notesController.text,
        );
        await DatabaseHelper.instance.insertDailyReport(newReport, feedsToSave);
      }

      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('خطا در ذخیره گزارش: $e'), backgroundColor: Colors.red),
        );
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_allFeeds == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(_isEditing ? 'ویرایش گزارش' : 'ثبت گزارش روزانه'),
          backgroundColor: Colors.teal.shade800,
          foregroundColor: Colors.white,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final jalaliDate = Jalali.fromDateTime(_selectedReportDate!);
    final formattedDate = '${jalaliDate.year}/${jalaliDate.month.toString().padLeft(2, '0')}/${jalaliDate.day.toString().padLeft(2, '0')}';
    final remainingBagsAfterEntries = _getRemainingBagsAfterEntries();

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'ویرایش گزارش' : 'ثبت گزارش روزانه'),
        backgroundColor: Colors.teal.shade800,
        foregroundColor: Colors.white,
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!_isEditing && widget.initialDate != null)
              Card(
                elevation: 2,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    'ثبت گزارش برای: $formattedDate',
                    style: TextStyle(fontSize: 16, color: Colors.teal.shade800),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Card(
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'تلفات امروز',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.teal.shade800),
                    ),
                    const SizedBox(height: 12),
                    NumericTextFormField(
                      controller: _mortalityController,
                      decoration: InputDecoration(
                        labelText: 'تعداد تلفات',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Colors.teal.shade300)),
                      ),
                      validator: (value) {
                        if (value == null || value.isEmpty) return 'این فیلد الزامی است.';
                        final number = int.tryParse(value.replaceAll(',', ''));
                        if (number == null || number < 0) return 'عدد صحیح وارد کنید';
                        final adjustedFlock = _isEditing ? _remainingFlock! + (widget.report?.mortality ?? 0) : _remainingFlock!;
                        if (number > adjustedFlock) {
                          return 'تعداد تلفات نمی‌تواند بیشتر از موجودی باشد.\nموجودی: $adjustedFlock';
                        }
                        return null;
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'دان مصرفی',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.teal.shade800),
                        ),
                        IconButton(
                          onPressed: () => _addFeedEntry(),
                          icon: const Icon(Icons.add_circle, color: Colors.teal),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ...List.generate(_feedEntries.length, (index) {
                      final entry = _feedEntries[index];
                      final remainingBags = remainingBagsAfterEntries[index];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8.0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: DropdownButtonFormField<String>(
                                    value: entry.feedType,
                                    items: _feedTypes.map((type) => DropdownMenuItem(value: type, child: Text(type))).toList(),
                                    onChanged: (value) {
                                      if (value != null) {
                                        setState(() => entry.feedType = value);
                                        _updateCalculatedWeight(index);
                                      }
                                    },
                                    decoration: InputDecoration(
                                      labelText: 'نوع دان',
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Colors.teal.shade300)),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  flex: 2,
                                  child: NumericTextFormField(
                                    controller: entry.bagCountController,
                                    decoration: InputDecoration(
                                      labelText: 'تعداد کیسه',
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Colors.teal.shade300)),
                                    ),
                                    onChanged: (_) => _updateCalculatedWeight(index),
                                    validator: (value) {
                                      if (value == null || value.isEmpty) return 'تعداد کیسه را وارد کنید';
                                      final number = int.tryParse(value.replaceAll(',', ''));
                                      if (number == null || number < 0) return 'عدد صحیح وارد کنید';
                                      return null;
                                    },
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.remove_circle_outline, color: Colors.red),
                                  onPressed: () => _removeFeedEntry(index),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'وزن کل: ${entry.calculatedWeight} کیلو',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.black87),
                                ),
                                Text(
                                  'باقی‌مانده پس از مصرف: $remainingBags کیسه',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: remainingBags < 0
                                        ? Colors.red
                                        : Colors.deepOrange,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'دارو و واکسن',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.teal.shade800),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _medicineController,
                      decoration: InputDecoration(
                        labelText: 'دارو و واکسن (اختیاری)',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Colors.teal.shade300)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              elevation: 2,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ملاحظات',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.teal.shade800),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _notesController,
                      decoration: InputDecoration(
                        labelText: 'ملاحظات (اختیاری)',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Colors.teal.shade300)),
                      ),
                      maxLines: 3,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _isSaving ? null : _saveForm,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.teal.shade700,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: _isSaving
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white))
                  : Text(
                      _isEditing ? 'ذخیره تغییرات' : 'ثبت گزارش',
                      style: const TextStyle(fontSize: 16, color: Colors.white),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _mortalityController.dispose();
    _medicineController.dispose();
    _notesController.dispose();
    for (var entry in _feedEntries) {
      entry.bagCountController.dispose();
    }
    super.dispose();
  }
}
