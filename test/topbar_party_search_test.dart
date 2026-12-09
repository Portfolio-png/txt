import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:paper/app/shell/app_topbar.dart';
import 'package:provider/provider.dart';

/// On the Mac the master screens search from the top bar. Vendors had only a
/// title there, so there was no way to search vendors on a desktop.
void main() {
  testWidgets('Clients and Vendors both get a top bar search that filters', (
    tester,
  ) async {
    final clients = ClientsProvider(
      repository: ApiClientRepository(useMockResponses: true),
    );
    final vendors = VendorsProvider(
      repository: ApiVendorRepository(
        client: http.Client(),
        baseUrl: '',
        useMockResponses: true,
      ),
    );
    final configs = <String, ShellTopStripConfig>{};
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: clients),
          ChangeNotifierProvider.value(value: vendors),
        ],
        child: Builder(
          builder: (context) {
            for (final key in [
              'configurator_clients',
              'configurator_vendors',
            ]) {
              configs[key] = resolveTopStrip(key, context);
            }
            return const SizedBox();
          },
        ),
      ),
    );

    final clientSearch = configs['configurator_clients']!.search;
    final vendorSearch = configs['configurator_vendors']!.search;
    expect(clientSearch, isNotNull);
    expect(vendorSearch, isNotNull);

    vendorSearch!.onChanged('chakan');
    expect(vendors.searchQuery, 'chakan');
    clientSearch!.onChanged('bhosari');
    expect(clients.searchQuery, 'bhosari');
  });
}
