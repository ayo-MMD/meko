/// Date, time and money formatting for the UK driver app (no locale
/// package needed: English names, day-month order, 12-hour clock).
class MekoFormat {
  MekoFormat._();

  static const List<String> _weekdays = [
    'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun', //
  ];
  static const List<String> _longWeekdays = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
    'Sunday', //
  ];
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct',
    'Nov', 'Dec', //
  ];

  /// "Mon" for ISO weekday 1.
  static String shortWeekday(int isoWeekday) =>
      _weekdays[(isoWeekday - 1).clamp(0, 6)];

  /// "Jan" for month 1.
  static String shortMonth(int month) => _months[(month - 1).clamp(0, 11)];

  /// "Monday" for ISO weekday 1.
  static String weekdayName(int isoWeekday) =>
      _longWeekdays[(isoWeekday - 1).clamp(0, 6)];

  /// "Tue 5 May" (local time), with the year when it isn't this year.
  static String date(DateTime value, {DateTime? now}) {
    final local = value.toLocal();
    final year = (now ?? DateTime.now()).year == local.year
        ? ''
        : ' ${local.year}';
    return '${_weekdays[local.weekday - 1]} ${local.day} '
        '${_months[local.month - 1]}$year';
  }

  /// "12:00 PM" (local time).
  static String time(DateTime value) {
    final local = value.toLocal();
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    return '$hour:$minute ${local.hour < 12 ? 'AM' : 'PM'}';
  }

  /// "Wed 17 Feb, 12:00 PM".
  static String dateTime(DateTime value, {DateTime? now}) =>
      '${date(value, now: now)}, ${time(value)}';

  /// "09:00" (24-hour database time) → "9:00 AM".
  static String clock(String hhmm) {
    final parts = hhmm.split(':');
    final h = int.tryParse(parts.first);
    final m = parts.length > 1 ? int.tryParse(parts[1]) : 0;
    if (h == null || m == null) return hhmm;
    return time(DateTime(2000, 1, 1, h, m));
  }

  /// "£80" (whole pounds) or "£80.50".
  static String gbp(num amount) {
    final whole = amount == amount.roundToDouble();
    return '£${whole ? amount.round().toString() : amount.toStringAsFixed(2)}';
  }

  /// "£80 – £160", "£80", or `null` when neither bound is known.
  static String? gbpRange(num? min, num? max) {
    if (min == null && max == null) return null;
    if (min == null) return 'Up to ${gbp(max!)}';
    if (max == null || max == min) return gbp(min);
    return '${gbp(min)} – ${gbp(max)}';
  }

  /// "just now", "5 minutes ago", "2 days ago", or the date.
  static String ago(DateTime value, {DateTime? now}) {
    final diff = (now ?? DateTime.now()).difference(value);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return _plural(diff.inMinutes, 'minute');
    if (diff.inHours < 24) return _plural(diff.inHours, 'hour');
    if (diff.inDays < 7) return _plural(diff.inDays, 'day');
    return date(value, now: now);
  }

  static String _plural(int n, String unit) =>
      '$n $unit${n == 1 ? '' : 's'} ago';
}
