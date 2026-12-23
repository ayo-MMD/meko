import 'enums.dart';

/// Data model for the `vehicle` table.
///
/// The spec columns (make, year, registration, …) are optional: the Vgate
/// doesn't report them, so they stay empty until the mechanic fills them in.
class Vehicle {
  const Vehicle({
    required this.id,
    required this.userId,
    required this.customerId,
    this.createdAt,
    this.name,
    this.model,
    this.connectionType = ConnectionType.none,
    this.vin,
    this.make,
    this.year,
    this.registration,
    this.transmission,
    this.fuelType,
    this.engineSize,
    this.imageUrl,
    this.lastSyncedAt,
  });

  final String id;
  final DateTime? createdAt;
  final String? name;
  final String? model;
  final String userId;
  final ConnectionType connectionType;
  final String customerId;
  final String? vin;
  final String? make;
  final int? year;

  /// UK number plate, e.g. "FE53 BBY".
  final String? registration;
  final String? transmission;

  /// e.g. "Petrol", "Diesel".
  final String? fuelType;
  final String? engineSize;
  final String? imageUrl;

  /// Last time the app scanned this car.
  final DateTime? lastSyncedAt;

  bool get isDiesel => fuelType?.toLowerCase().contains('diesel') ?? false;

  /// "2013 Toyota Avalon", falling back to the name or "Your car".
  String get displayName {
    final makeModel = [
      if (_filled(make)) make!.trim(),
      if (_filled(model)) model!.trim(),
    ];
    if (makeModel.isNotEmpty) {
      return [if (year != null) '$year', ...makeModel].join(' ');
    }
    if (_filled(name)) return name!.trim();
    return 'Your car';
  }

  static bool _filled(String? value) =>
      value != null && value.trim().isNotEmpty;

  factory Vehicle.fromJson(Map<String, dynamic> json) {
    DateTime? date(String key) =>
        json[key] is String ? DateTime.tryParse(json[key] as String) : null;
    return Vehicle(
      id: json['id'] as String? ?? '',
      createdAt: date('created_at'),
      name: json['name'] as String?,
      model: json['model'] as String?,
      userId: json['user_id'] as String? ?? '',
      connectionType: ConnectionType.fromString(
        json['connection_type'] as String?,
      ),
      customerId: json['customer_id'] as String? ?? '',
      vin: json['vin'] as String?,
      make: json['make'] as String?,
      year: (json['year'] as num?)?.toInt(),
      registration: json['registration'] as String?,
      transmission: json['transmission'] as String?,
      fuelType: json['fuel_type'] as String?,
      engineSize: json['engine_size'] as String?,
      imageUrl: json['image_url'] as String?,
      lastSyncedAt: date('last_synced_at'),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'model': model,
    'user_id': userId,
    'connection_type': connectionType.toJson,
    'customer_id': customerId,
    'vin': vin,
    'make': make,
    'year': year,
    'registration': registration,
    'transmission': transmission,
    'fuel_type': fuelType,
    'engine_size': engineSize,
    'image_url': imageUrl,
  };
}
