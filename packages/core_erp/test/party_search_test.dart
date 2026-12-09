import 'package:core_erp/core/domain/address_parts.dart';
import 'package:core_erp/core/domain/party_search.dart';
import 'package:core_erp/features/clients/domain/client_definition.dart';
import 'package:core_erp/features/clients/domain/party_contact.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/vendors/domain/vendor_definition.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:flutter_test/flutter_test.dart';

final _when = DateTime(2026, 12, 9);

ClientDefinition _client() => ClientDefinition(
  id: 1,
  name: 'Shree Ganesh Auto Components',
  alias: 'SGAC',
  gstNumber: '27AABCS1234F1Z5',
  address: '',
  addressParts: const AddressParts(
    line1: 'Plot 14, MIDC',
    city: 'Bhosari',
    district: 'Pune',
    state: 'Maharashtra',
    pincode: '411026',
  ),
  isArchived: false,
  usageCount: 0,
  createdAt: _when,
  updatedAt: _when,
  contactName: 'Ramesh Patil',
  phone: '9820012345',
  email: 'ramesh@sgac.in',
  contacts: const [
    PartyContact(name: 'Ramesh Patil', phone: '9820012345', isPrimary: true),
    PartyContact(
      name: 'Sunita Kulkarni',
      designation: 'Purchase',
      phone: '+91-98220-55443',
      email: 'purchase@sgac.in',
    ),
    PartyContact(name: 'Left Company', phone: '9000000000', isArchived: true),
  ],
);

VendorDefinition _vendor() => VendorDefinition(
  id: 2,
  name: 'Mahalaxmi Steels',
  alias: '',
  gstNumber: '27AAFFM9876K1Z2',
  address: '',
  addressParts: const AddressParts(city: 'Chakan', state: 'Maharashtra'),
  contactName: 'Vijay Shah',
  phone: '020 2712 3456',
  email: 'sales@mahalaxmi.co',
  isArchived: false,
  usageCount: 0,
  createdAt: _when,
  updatedAt: _when,
);

void main() {
  group('client search', () {
    bool hit(String q) => ClientsProvider.clientMatchesSearch(_client(), q);

    test('finds by name, alias and GST, any case', () {
      expect(hit('ganesh auto'), isTrue);
      expect(hit('sgac'), isTrue);
      expect(hit('27aabcs1234'), isTrue);
    });

    test('finds by any person at the company, not only the first', () {
      expect(hit('sunita'), isTrue);
      expect(hit('purchase'), isTrue);
      expect(hit('purchase@sgac'), isTrue);
    });

    test('finds by phone typed with or without spaces and dashes', () {
      expect(hit('98220 55443'), isTrue);
      expect(hit('9822055443'), isTrue);
      expect(hit('98200-12345'), isTrue);
    });

    test('finds by town, district and pincode from the typed address', () {
      expect(hit('bhosari'), isTrue);
      expect(hit('pune'), isTrue);
      expect(hit('411026'), isTrue);
    });

    test('a person who has left the company is not a match', () {
      expect(hit('left company'), isFalse);
      expect(hit('9000000000'), isFalse);
    });

    test('something unrelated is not a match', () {
      expect(hit('mahalaxmi'), isFalse);
    });
  });

  group('vendor search', () {
    bool hit(String q) => VendorsProvider.vendorMatchesSearch(_vendor(), q);

    test('finds by name, contact, email and GST', () {
      expect(hit('mahalaxmi'), isTrue);
      expect(hit('vijay'), isTrue);
      expect(hit('sales@'), isTrue);
      expect(hit('27AAFFM'), isTrue);
    });

    test('finds by phone with the spaces left out', () {
      expect(hit('02027123456'), isTrue);
      expect(hit('2712 3456'), isTrue);
    });

    test('finds by town from the typed address', () {
      expect(hit('chakan'), isTrue);
    });

    test('something unrelated is not a match', () {
      expect(hit('bhosari'), isFalse);
    });
  });

  group('partySearchMatches', () {
    test('an empty search matches everything', () {
      expect(partySearchMatches(const ['anything'], ''), isTrue);
      expect(partySearchMatches(const ['anything'], '   '), isTrue);
    });

    test('runs of spaces in the search are treated as one', () {
      expect(
        partySearchMatches(const ['Shree Ganesh'], 'shree   ganesh'),
        isTrue,
      );
    });

    test('one or two characters are not matched with punctuation dropped', () {
      // "b1" is too short to mean a number, so "B-1" is not found by it.
      expect(partySearchMatches(const ['B-1'], 'b1'), isFalse);
    });
  });
}
