import 'dart:convert';

import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/features/items/presentation/widgets/part_photo_gallery.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/app/shell/navigation_provider.dart';
import 'package:paper/features/dies/presentation/providers/die_provider.dart';
import 'package:provider/provider.dart';

import 'support/harness.dart';

// A die's photos from its own form (L36): before, the form queued a loose
// file onto the die's photo list, which the die's gallery never saw and the
// five-photo limit never counted. Now a new die is saved first ("Save & add
// photos"), its gallery opens on it, and the photo is the gallery's.
//
// `scripts/e2e-ui.sh die_photo` then reads the row out of SQLite: one
// uploaded_assets row for the die, and the die's photo list naming it.

const _toolCode = 'E2E-DIE-PH1';

final _photo = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAGCAIAAABxZ0isAAAAEUlEQVR4nGM4oaGBFTEMpAQAgPc0gUXKIv0AAAAASUVORK5CYII=',
);

Finder _key(String value) => find.byKey(ValueKey<String>(value));

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Finder _inGallery(String text) =>
    find.descendant(of: _key('part_photo_gallery'), matching: find.text(text));

void main() {
  ensureBinding();

  testWidgets('a new die: Save & add photos opens its gallery, and the photo is the die\'s', (
    tester,
  ) async {
    PartPhotoGallery.debugPickFiles = () async => [
      XFile.fromData(_photo, path: '/tmp/e2e-die.png', mimeType: 'image/png'),
    ];
    addTearDown(() => PartPhotoGallery.debugPickFiles = null);

    await bootApp(tester);
    final shell = tester.element(find.byKey(const ValueKey<String>('sidebar_tile_item_sheet')));
    Provider.of<NavigationProvider>(shell, listen: false)
        .select('configurator_dies', skipTransition: true);
    await pumpUntil(tester, find.text('Add Die'), reason: 'the Dies screen should open');
    await tester.tap(find.text('Add Die'));
    await pumpUntil(tester, _key('die-save-add-photos'),
        reason: 'a new die offers to save first and then take photos');
    dumpVisibleText(tester, 'E2E new die form');

    await tester.enterText(_field('Tool Code / ID'), _toolCode);
    await tester.enterText(_field('Die Name'), 'E2E photo die');
    await tester.pump();
    await tester.ensureVisible(_key('die-save-add-photos'));
    await tester.tap(_key('die-save-add-photos'));
    await pumpUntil(tester, _key('gallery_count'),
        reason: 'saved, the die\'s gallery should open on it');
    expect(_inGallery('0 of 5'), findsOneWidget);

    await tester.tap(_key('gallery_add_0'));
    await pumpUntil(tester, _key('gallery_from_computer'), reason: 'a + slot asks how');
    await tester.tap(_key('gallery_from_computer'));
    await pumpUntil(tester, _inGallery('1 of 5'), reason: 'the file should be held');
    await tester.tap(_key('gallery_save'));
    await pumpUntil(tester, find.textContaining('Photos saved'),
        reason: 'Save should keep the photo and close');
    await pumpUntilGone(tester, _key('part_photo_gallery'), timeout: const Duration(seconds: 10));
    await pumpUntilGone(tester, _key('die-save-add-photos'), timeout: const Duration(seconds: 10));
    await waitForQueue(tester);
    // The list shows the die it was opened from, without a manual refresh.
    await pumpUntil(tester, find.textContaining(_toolCode),
        timeout: const Duration(seconds: 15),
        reason: 'the new die should be on the Dies screen');

    final context = tester.element(find.text('Add Die'));
    final dies = Provider.of<DiesProvider>(context, listen: false);
    await tester.runAsync(() => dies.refresh());
    final die = dies.dies.firstWhere((d) => d.toolCode == _toolCode);
    expect(int.tryParse(die.id), isNotNull, reason: 'numbered by the server: ${die.id}');
    final photos = Provider.of<EntityPhotosProvider>(context, listen: false);
    final kept = (await tester.runAsync(() => photos.partPhotos(die.id, owner: PhotoOwner.die)))!;
    expect(kept, hasLength(1), reason: 'the photo is in the die\'s gallery');
    expect(kept.single.isPrimary, isTrue);
    dumpVisibleText(tester, 'E2E after the die gallery');
  });
}
