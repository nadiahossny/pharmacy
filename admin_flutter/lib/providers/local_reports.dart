import 'dart:io';
import 'package:flutter/foundation.dart';
import '../data/ledger.dart';
import '../data/pharmafly_preview.dart';
import '../data/pharmacy_repository.dart';

Future<Json> _parseReport(Json args) async => (await PharmaflyPreview.parse(
  args['name'] as String,
  args['bytes'] as Uint8List,
)).data;

/// Per unlocked repository; preview rows never enter the synchronized ledger.
class LocalReports extends ChangeNotifier {
  static const defaultDataDir = r'D:\projects\pharmacy data';
  static const defaultReportFiles = [
    'tkreer el makhzoon.xlsx',
    'takrer moshtaraiat.xlsx',
    'takreer enteha2 el sala7eiia.xlsx',
    'takreer el nawa2es.xlsx',
    'asnaf matba3etsh mn 90 youm.xlsx',
    'takreer el asnaf.xlsx',
    'el mabee3at bta3et mn 2024 le 2026.xlsx',
  ];
  static final _stores = Expando<LocalReports>();
  static LocalReports of(PharmacyRepository repo) =>
      _stores[repo] ??= LocalReports._(repo);
  final PharmacyRepository repository;
  LocalReports._(this.repository) {
    ready = load();
  }
  late Future<void> ready;
  List<LegacyReport> reports = [];
  List<Json> issues = [];
  Map<String, Json> shortageEdits = {};
  bool busy = false;
  String? error;
  String progress = '';
  Future<void> load({bool includeDiskDefaults = false}) async {
    busy = true;
    try {
      reports = await PharmaflyPreview.loadLocal(repository.db);
      shortageEdits = {
        for (final r in await repository.db.list('preview_shortage_edit'))
          r['id'] as String: r,
      };
      issues = PharmaflyPreview.reconcile(reports);
      notifyListeners();
      if (includeDiskDefaults &&
          !Platform.environment.containsKey('FLUTTER_TEST')) {
        await loadFromDirectory(defaultDataDir);
      }
    } catch (e) {
      error = e.toString();
    }
    busy = false;
    progress = '';
    notifyListeners();
  }

  Future<void> loadFromDirectory(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return;
    var changed = false;
    for (final fileName in defaultReportFiles) {
      if (reports.any((r) => r.name == fileName)) continue;
      final file = File('${dir.path}${Platform.pathSeparator}$fileName');
      if (!await file.exists()) continue;
      progress = fileName;
      notifyListeners();
      final bytes = await file.readAsBytes();
      final parsed = LegacyReport(
        await compute(_parseReport, {'name': fileName, 'bytes': bytes}),
      );
      await PharmaflyPreview.saveLocal(repository.db, parsed);
      reports = [
        ...reports.where((r) => r.id != parsed.id && r.kind != parsed.kind),
        parsed,
      ];
      changed = true;
      if (parsed.kind == LegacyReportKind.stock) {
        await _seedStockProductsIfNeeded();
      }
      notifyListeners();
    }
    if (changed) {
      await _seedStockProductsIfNeeded();
      issues = await compute(_reconcile, reports.map((r) => r.data).toList());
      notifyListeners();
    } else if (reports.any((r) => r.kind == LegacyReportKind.stock)) {
      await _seedStockProductsIfNeeded();
    }
  }

  Future<void> _seedStockProductsIfNeeded() async {
    // Cloud-synced imports use PharmaflyImporter + PharmacyRepository.importPharmaflyBatch
    // instead of un-queued local-only seeding.
  }

  Future<void> add(Map<String, Uint8List> files) async {
    if (busy) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      for (final entry in files.entries) {
        progress = entry.key;
        notifyListeners();
        final parsed = LegacyReport(
          await compute(_parseReport, {
            'name': entry.key,
            'bytes': entry.value,
          }),
        );
        await PharmaflyPreview.saveLocal(repository.db, parsed);
        reports = [...reports.where((r) => r.id != parsed.id), parsed];
      }
      issues = await compute(_reconcile, reports.map((r) => r.data).toList());
    } catch (e) {
      error = e.toString();
    } finally {
      busy = false;
      progress = '';
      notifyListeners();
    }
  }

  static List<Json> _reconcile(List<Json> rows) =>
      PharmaflyPreview.reconcile(rows.map(LegacyReport.new).toList());
  LegacyReport? report(LegacyReportKind kind) =>
      reports.where((r) => r.kind == kind).lastOrNull;
  Future<void> setAsOf(LegacyReport report, String date) async {
    final updated = LegacyReport({...report.data, 'as_of': date});
    await PharmaflyPreview.saveLocal(repository.db, updated);
    reports = reports.map((r) => r.id == report.id ? updated : r).toList();
    notifyListeners();
  }

  Future<void> editShortage(String id, Json data) async {
    final row = {...data, 'id': id};
    await repository.db.put('preview_shortage_edit', row);
    shortageEdits[id] = row;
    notifyListeners();
  }
}
