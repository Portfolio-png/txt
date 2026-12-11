import 'package:core_erp/features/items/data/models/item_api_models.dart';
import 'package:core_erp/features/items/domain/item_inputs.dart';
import 'package:core_erp/features/items/domain/part_code.dart';
import 'package:core_erp/features/items/domain/part_name.dart';
import 'package:flutter_test/flutter_test.dart';

// Owner, 2026-12-11: die generations are labelled 7A, 7B on the floor, so a
// Part No holds letters. The number stays a number; the letters sit beside
// it (partNoSuffix). The server's half is item-part-identity.test.js.
void main() {
  test('what a Part No may be', () {
    expect(parsePartNo('7'), (no: 7, suffix: ''));
    expect(parsePartNo(' 7b '), (no: 7, suffix: 'B'));
    expect(parsePartNo('48 ab'), (no: 48, suffix: 'AB'));
    for (final bad in ['', 'B', 'B7', '7B2', '7ABCD', '0', '0A', '-7', '7.5']) {
      expect(parsePartNo(bad), isNull, reason: bad);
    }
  });

  test('the code ends in the number with its letters', () {
    expect(
      buildPartCode(
        groupName: 'Switch Action',
        setName: 'Dolly',
        itemName: 'Patti',
        partNo: 7,
        partNoSuffix: 'B',
      ),
      'SADP7B',
    );
    expect(
      variantCodeFromPartCode('SADP7B', valueCodes: ['B', '22']),
      'SADPB227B',
    );
    expect(
      variantCodeFromPartCode('SADP48', valueCodes: ['B', '22']),
      'SADPB2248',
    );
  });

  test('a part name carries the letters once', () {
    expect(partNameWithNo('Patti', 7, 'B'), 'Patti No. 7B');
    expect(partNameWithNo('Patti No. 7B', 7, 'B'), 'Patti No. 7B');
    // Handed on to a caller that knows only the number.
    expect(partNameWithNo('Patti No. 7B', 7), 'Patti No. 7B');
    expect(partNameWithNo('Patti', 7), 'Patti No. 7');
  });

  test('the record reads them; a save says them only when it means to', () {
    final item = ItemDto.fromJson({
      'id': 1,
      'name': 'Patti',
      'groupId': 2,
      'unitId': 3,
      'partNo': 7,
      'partNoSuffix': 'B',
      'createdAt': '2026-12-11T00:00:00.000Z',
      'updatedAt': '2026-12-11T00:00:00.000Z',
    }).toDomain();
    expect(item.partNoLabel, '7B');

    Map<String, dynamic> sent({
      int? no,
      String? suffix,
      bool specified = false,
    }) => UpdateItemRequest.fromInput(
      UpdateItemInput(
        id: 1,
        name: 'Patti',
        displayName: 'Patti',
        groupId: 2,
        unitId: 3,
        partNo: no,
        partNoSuffix: suffix,
        partIdentitySpecified: specified,
      ),
    ).toJson();
    expect(sent().containsKey('partNoSuffix'), isFalse, reason: 'kept');
    expect(sent(no: 7).containsKey('partNoSuffix'), isFalse);
    expect(sent(no: 7, suffix: 'B')['partNoSuffix'], 'B');
    expect(sent(no: 8, specified: true)['partNoSuffix'], '');
  });
}
