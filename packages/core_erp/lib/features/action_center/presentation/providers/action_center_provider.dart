import 'package:flutter/foundation.dart';

import '../../../../core/services/party_import_service.dart';
import '../../data/action_center_repository.dart';
import '../../domain/action_center_models.dart';

class ActionCenterProvider extends ChangeNotifier {
  ActionCenterProvider({required ActionCenterRepository repository})
    : _repository = repository;

  final ActionCenterRepository _repository;

  List<ActionCenterIssue> _issues = const <ActionCenterIssue>[];
  List<TrashedRecord> _trash = const <TrashedRecord>[];
  List<ImportProblem> _importProblems = const <ImportProblem>[];
  bool _isLoading = false;
  bool _hasLoaded = false;
  String? _errorMessage;
  final Set<String> _restoring = <String>{};

  List<ActionCenterIssue> get issues => _issues;
  List<TrashedRecord> get trash => _trash;

  /// Rows of imported client/vendor files that did not become records.
  List<ImportProblem> get importProblems => _importProblems;
  bool get isLoading => _isLoading;

  /// True once the first load has completed (success or failure). Used to show
  /// the full-screen spinner only on the very first load.
  bool get hasLoaded => _hasLoaded;
  String? get errorMessage => _errorMessage;

  int get errorCount => _issues.where((i) => i.isError).length;
  int get warningCount => _issues.where((i) => !i.isError).length;

  static String _key(String tableName, int recordId) => '$tableName#$recordId';

  bool isRestoring(String tableName, int recordId) =>
      _restoring.contains(_key(tableName, recordId));

  /// Re-fetch issues + trash. Called every time the screen opens so the data is
  /// never stale across a logout/login. The two endpoints are fetched
  /// independently: a failure of one still shows the other's results.
  Future<void> refresh() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    final errors = <String>[];
    // Both started before either is awaited, so the two round trips overlap;
    // each still fails on its own.
    final issuesFuture = _repository.getIssues();
    final trashFuture = _repository.listTrash();
    final problemsFuture = _repository.listImportProblems();
    try {
      _issues = await issuesFuture;
    } catch (error) {
      errors.add(error.toString());
    }
    try {
      _trash = await trashFuture;
    } catch (error) {
      errors.add(error.toString());
    }
    try {
      _importProblems = await problemsFuture;
    } catch (error) {
      errors.add(error.toString());
    }

    _errorMessage = errors.isEmpty ? null : errors.join('\n');
    _isLoading = false;
    _hasLoaded = true;
    notifyListeners();
  }

  /// Restore a record from the trash. Returns true on success, after which the
  /// issues + trash lists are refreshed so a resolved reference disappears.
  Future<bool> restore(String tableName, int recordId) async {
    final key = _key(tableName, recordId);
    if (_restoring.contains(key)) return false;
    _restoring.add(key);
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.restore(tableName, recordId);
      _restoring.remove(key);
      await refresh();
      return true;
    } catch (error) {
      _errorMessage = error.toString();
      _restoring.remove(key);
      notifyListeners();
      return false;
    }
  }

  /// Files what an import could not save (see PartyImportDialog). True once
  /// they are kept; the list here follows.
  Future<bool> recordImportProblems({
    required String kind,
    required String fileName,
    required List<PartyImportProblem> problems,
  }) async {
    try {
      await _repository.recordImportProblems(
        kind: kind,
        fileName: fileName,
        problems: problems,
      );
    } catch (_) {
      return false;
    }
    try {
      _importProblems = await _repository.listImportProblems();
      notifyListeners();
    } catch (_) {
      // Kept on the server; the list catches up on the next refresh.
    }
    return true;
  }

  /// Puts one import problem away; with no [id], all of them.
  Future<bool> dismissImportProblems({int? id}) async {
    final before = _importProblems;
    _importProblems = id == null
        ? const <ImportProblem>[]
        : [
            for (final p in before)
              if (p.id != id) p,
          ];
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.dismissImportProblems(id: id);
      return true;
    } catch (error) {
      _importProblems = before;
      _errorMessage = error.toString();
      notifyListeners();
      return false;
    }
  }
}
