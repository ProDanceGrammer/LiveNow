import 'package:flutter_riverpod/legacy.dart' show StateProvider;

/// Phone: the Calendar takes the whole screen (no app bar, view tabs or
/// bottom navigation). False by default: the Calendar opens normally and goes
/// full screen only through the `calendar-full-toggle` icon in its header; the
/// floating exit button sets it back to false.
final phoneCalendarFullProvider = StateProvider<bool>((ref) => false);

/// Phone: the Mindmap takes the whole screen (no app bar, tabs or navigation),
/// in portrait and landscape. Toggled by the Mindmap toolbar's full-screen
/// button, which stays visible to leave it.
final phoneMindmapFullProvider = StateProvider<bool>((ref) => false);
