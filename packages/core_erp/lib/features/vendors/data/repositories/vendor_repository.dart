import '../../domain/vendor_definition.dart';
import '../../domain/vendor_group.dart';
import '../../domain/vendor_inputs.dart';

abstract class VendorRepository {
  Future<void> init();
  Future<List<VendorDefinition>> getVendors();
  Future<VendorDefinition?> getVendor(int id);
  Future<VendorDefinition> createVendor(CreateVendorInput input);
  Future<VendorDefinition> updateVendor(UpdateVendorInput input);
  Future<void> deleteVendor(int id);
}

/// The vendor groups. Apart from [VendorRepository] so a host (or a test fake)
/// without groups need not answer for them.
abstract class VendorGroupRepository {
  Future<List<VendorGroup>> getVendorGroups();
  Future<VendorGroup> createVendorGroup(String name);
  Future<VendorGroup> renameVendorGroup(int id, String name);

  /// Makes the group hold exactly [vendorIds]; only their group changes.
  Future<void> setVendorGroupMembers(int id, List<int> vendorIds);

  /// Its vendors stay, in no group.
  Future<void> deleteVendorGroup(int id);
}
