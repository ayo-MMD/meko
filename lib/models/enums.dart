/// Shared Postgres enum types mapped to Dart.
///
/// Each enum corresponds to a `USER-DEFINED` type in the Supabase schema.
/// All enums include a safe [fromString] factory and a [toJson] getter
/// for reliable DB ↔ Dart mapping.
library;
// ---------------------------------------------------------------------------
// profile_status — user.status
// ---------------------------------------------------------------------------

enum ProfileStatus {
  active,
  inactive;

  static ProfileStatus fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'ACTIVE':
        return ProfileStatus.active;
      case 'INACTIVE':
        return ProfileStatus.inactive;
      default:
        return ProfileStatus.inactive;
    }
  }

  String get toJson => name.toUpperCase();

  String get label {
    switch (this) {
      case ProfileStatus.active:
        return 'Active';
      case ProfileStatus.inactive:
        return 'Inactive';
    }
  }
}

// ---------------------------------------------------------------------------
// connection_type — vehicle.connection_type (SMART_CAR, BLUETOOTH, MANUAL, NONE)
// ---------------------------------------------------------------------------

enum ConnectionType {
  smartCar,

  /// Vgate iCar Pro over Bluetooth LE.
  bluetooth,
  manual,
  none;

  static ConnectionType fromString(String? value) {
    switch (value?.toUpperCase().replaceAll('_', '')) {
      case 'SMARTCAR':
        return ConnectionType.smartCar;
      case 'BLUETOOTH':
      case 'VGATE':
        return ConnectionType.bluetooth;
      case 'MANUAL':
        return ConnectionType.manual;
      case 'NONE':
      default:
        return ConnectionType.none;
    }
  }

  String get toJson => switch (this) {
    ConnectionType.smartCar => 'SMART_CAR',
    ConnectionType.bluetooth => 'BLUETOOTH',
    ConnectionType.manual => 'MANUAL',
    ConnectionType.none => 'NONE',
  };

  String get label => switch (this) {
    ConnectionType.smartCar => 'Smartcar',
    ConnectionType.bluetooth => 'Vgate adapter',
    ConnectionType.manual => 'Manual',
    ConnectionType.none => 'None',
  };
}

// ---------------------------------------------------------------------------
// billing_type — mechanic_settings.billing_type
// ---------------------------------------------------------------------------

enum BillingType {
  fixed,
  percentage;

  static BillingType fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'FIXED':
        return BillingType.fixed;
      case 'PERCENTAGE':
        return BillingType.percentage;
      default:
        return BillingType.fixed;
    }
  }

  String get toJson => name.toUpperCase();
}

// ---------------------------------------------------------------------------
// frequency — mechanic_settings.frequency, subscription.frequency
// ---------------------------------------------------------------------------

enum Frequency {
  weekly,
  monthly,
  yearly;

  static Frequency fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'WEEKLY':
        return Frequency.weekly;
      case 'MONTHLY':
        return Frequency.monthly;
      case 'YEARLY':
        return Frequency.yearly;
      default:
        return Frequency.monthly;
    }
  }

  String get toJson => name.toUpperCase();

  String get label {
    switch (this) {
      case Frequency.weekly:
        return 'Weekly';
      case Frequency.monthly:
        return 'Monthly';
      case Frequency.yearly:
        return 'Yearly';
    }
  }
}

// ---------------------------------------------------------------------------
// notification_severity — notification.severity
// ---------------------------------------------------------------------------

enum NotificationSeverity {
  critical,
  high,
  medium,
  low;

  /// Severities shown under the fault list's "High" tab.
  bool get isHighRisk =>
      this == NotificationSeverity.critical ||
      this == NotificationSeverity.high;

  static NotificationSeverity fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'CRITICAL':
        return NotificationSeverity.critical;
      case 'HIGH':
        return NotificationSeverity.high;
      case 'MEDIUM':
        return NotificationSeverity.medium;
      case 'LOW':
        return NotificationSeverity.low;
      default:
        return NotificationSeverity.medium;
    }
  }

  String get toJson => name.toUpperCase();

  String get label {
    switch (this) {
      case NotificationSeverity.critical:
        return 'Critical';
      case NotificationSeverity.high:
        return 'High';
      case NotificationSeverity.medium:
        return 'Medium';
      case NotificationSeverity.low:
        return 'Low';
    }
  }
}

// ---------------------------------------------------------------------------
// notification_status — notification.status (PENDING, BOOKED, RESOLVED)
// ---------------------------------------------------------------------------

enum NotificationStatus {
  /// Open fault with no appointment yet ("Unbooked").
  pending,

  /// An appointment has been booked for this fault.
  booked,
  resolved;

  static NotificationStatus fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'PENDING':
        return NotificationStatus.pending;
      case 'BOOKED':
        return NotificationStatus.booked;
      case 'RESOLVED':
        return NotificationStatus.resolved;
      default:
        return NotificationStatus.pending;
    }
  }

  String get toJson => name.toUpperCase();

  String get label => switch (this) {
    NotificationStatus.pending => 'Unbooked',
    NotificationStatus.booked => 'Booked',
    NotificationStatus.resolved => 'Resolved',
  };
}

// ---------------------------------------------------------------------------
// appointment.status (text: upcoming, active_job, completed, cancelled)
// ---------------------------------------------------------------------------

enum AppointmentStatus {
  upcoming,

  /// The mechanic is working on the car.
  activeJob,
  completed,
  cancelled;

  static AppointmentStatus fromString(String? value) {
    switch (value?.toLowerCase()) {
      case 'active_job':
        return AppointmentStatus.activeJob;
      case 'completed':
        return AppointmentStatus.completed;
      case 'cancelled':
        return AppointmentStatus.cancelled;
      case 'upcoming':
      default:
        return AppointmentStatus.upcoming;
    }
  }

  String get toJson => switch (this) {
    AppointmentStatus.upcoming => 'upcoming',
    AppointmentStatus.activeJob => 'active_job',
    AppointmentStatus.completed => 'completed',
    AppointmentStatus.cancelled => 'cancelled',
  };

  String get label => switch (this) {
    AppointmentStatus.upcoming => 'Upcoming',
    AppointmentStatus.activeJob => 'In progress',
    AppointmentStatus.completed => 'Completed',
    AppointmentStatus.cancelled => 'Cancelled',
  };

  /// Still going ahead (shown under "Upcoming").
  bool get isLive =>
      this == AppointmentStatus.upcoming || this == AppointmentStatus.activeJob;
}

// ---------------------------------------------------------------------------
// appointment.location_type (text: workshop, driver)
// ---------------------------------------------------------------------------

enum AppointmentLocation {
  /// At the mechanic's workshop.
  workshop,

  /// At an address the driver gives (mobile repair).
  driver;

  static AppointmentLocation fromString(String? value) =>
      value?.toLowerCase() == 'driver'
      ? AppointmentLocation.driver
      : AppointmentLocation.workshop;

  String get toJson => name;

  String get label => switch (this) {
    AppointmentLocation.workshop => 'At the workshop',
    AppointmentLocation.driver => 'At my address',
  };
}

// ---------------------------------------------------------------------------
// dtc_catalog.source (text)
// ---------------------------------------------------------------------------

enum DtcSource {
  /// Added by hand by the Meko team.
  seedReference,

  /// Written by the dtc-explain Edge Function (OpenAI) on first scan.
  aiGenerated,

  /// Checked by a mechanic.
  mechanicVerified;

  static DtcSource fromString(String? value) {
    switch (value?.toLowerCase()) {
      case 'ai_generated':
        return DtcSource.aiGenerated;
      case 'mechanic_verified':
        return DtcSource.mechanicVerified;
      default:
        return DtcSource.seedReference;
    }
  }
}

// ---------------------------------------------------------------------------
// cost_estimate.basis — how the driver's "cost to fix now" was worked out
// ---------------------------------------------------------------------------

enum CostBasis {
  /// Typed into `dtc_catalog` by hand.
  catalogue,

  /// The code's likely parts at UK prices plus the mechanic's labour rate.
  mechanicRates,

  /// The dtc-explain AI's guess.
  aiEstimate;

  static CostBasis fromString(String? value) {
    switch (value?.toLowerCase()) {
      case 'mechanic_rates':
        return CostBasis.mechanicRates;
      case 'ai_estimate':
        return CostBasis.aiEstimate;
      default:
        return CostBasis.catalogue;
    }
  }
}

// ---------------------------------------------------------------------------
// transaction_status — transaction.status
// ---------------------------------------------------------------------------

enum TransactionStatus {
  pending,
  success,
  failed;

  static TransactionStatus fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'PENDING':
        return TransactionStatus.pending;
      case 'SUCCESS':
        return TransactionStatus.success;
      case 'FAILED':
        return TransactionStatus.failed;
      default:
        return TransactionStatus.pending;
    }
  }

  String get toJson => name.toUpperCase();
}

// ---------------------------------------------------------------------------
// transaction_entry — transaction.entry
// ---------------------------------------------------------------------------

enum TransactionEntry {
  credit,
  debit;

  static TransactionEntry fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'CREDIT':
        return TransactionEntry.credit;
      case 'DEBIT':
        return TransactionEntry.debit;
      default:
        return TransactionEntry.credit;
    }
  }

  String get toJson => name.toUpperCase();
}

// ---------------------------------------------------------------------------
// transaction_channel — transaction.channel
// ---------------------------------------------------------------------------

enum TransactionChannel {
  card,
  transfer,
  wallet;

  static TransactionChannel fromString(String? value) {
    switch (value?.toUpperCase()) {
      case 'CARD':
        return TransactionChannel.card;
      case 'TRANSFER':
        return TransactionChannel.transfer;
      case 'WALLET':
        return TransactionChannel.wallet;
      default:
        return TransactionChannel.card;
    }
  }

  String get toJson => name.toUpperCase();
}
