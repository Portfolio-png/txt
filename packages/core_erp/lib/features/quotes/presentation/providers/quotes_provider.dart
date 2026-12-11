import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../../core/sync/replica_session.dart';
import '../../data/quote_repository.dart';
import '../../domain/quote_models.dart';

class QuotesProvider extends ChangeNotifier {
  QuotesProvider({required QuoteRepository repository})
    : _repository = repository {
    _deltaSubscription = ReplicaSession.instance.changedTables.listen((tables) {
      if (tables.contains('quotes') || tables.contains('orders')) {
        unawaited(loadQuotes());
      }
    });
    _replacedSubscription = ReplicaSession.instance.workspaceReplaced.listen((_) {
      unawaited(loadQuotes());
    });
  }

  final QuoteRepository _repository;
  StreamSubscription<Set<String>>? _deltaSubscription;
  StreamSubscription<void>? _replacedSubscription;

  List<QuoteRecord> _quotes = <QuoteRecord>[];
  bool _isLoading = false;
  bool _isSaving = false;
  bool _hasLoaded = false;
  String? _errorMessage;

  List<QuoteRecord> get quotes => List<QuoteRecord>.unmodifiable(_quotes);
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  bool get hasLoaded => _hasLoaded;
  String? get errorMessage => _errorMessage;

  Future<void> loadQuotes({
    String search = '',
    String status = '',
    int? clientId,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _quotes = await _repository.getQuotes(
        search: search,
        status: status,
        clientId: clientId,
      );
      _hasLoaded = true;
    } catch (error) {
      _errorMessage = '$error';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<QuoteRecord?> createQuote(QuoteSaveInput input) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final created = await _repository.createQuote(input);
      _quotes = <QuoteRecord>[created, ..._quotes];
      return created;
    } catch (error) {
      _errorMessage = '$error';
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<QuoteRecord?> updateQuote(int id, QuoteSaveInput input) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await _repository.updateQuote(id, input);
      _quotes = _quotes
          .map((q) => q.id == updated.id ? updated : q)
          .toList(growable: false);
      return updated;
    } catch (error) {
      _errorMessage = '$error';
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<QuoteRecord?> updateStatus(int id, QuoteStatus status) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await _repository.updateStatus(id, status);
      _quotes = _quotes
          .map((q) => q.id == updated.id ? updated : q)
          .toList(growable: false);
      return updated;
    } catch (error) {
      _errorMessage = '$error';
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<QuoteConvertResult?> convertToOrder(
    int id, {
    String? orderNo,
    String? poNumber,
  }) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final result = await _repository.convertToOrder(
        id,
        orderNo: orderNo,
        poNumber: poNumber,
      );
      _quotes = _quotes
          .map((q) => q.id == result.quote.id ? result.quote : q)
          .toList(growable: false);
      return result;
    } catch (error) {
      _errorMessage = '$error';
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<bool> deleteQuote(int id) async {
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.deleteQuote(id);
      _quotes = _quotes.where((q) => q.id != id).toList(growable: false);
      return true;
    } catch (error) {
      _errorMessage = '$error';
      return false;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<String> uploadCadFile({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) => _repository.uploadCadFile(
    bytes: bytes,
    fileName: fileName,
    contentType: contentType,
  );

  Future<Uint8List?> fetchCadBytes({required String objectKey}) =>
      _repository.fetchCadBytes(objectKey: objectKey);

  @override
  void dispose() {
    _deltaSubscription?.cancel();
    _replacedSubscription?.cancel();
    super.dispose();
  }
}
