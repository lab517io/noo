import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/fonts.dart';

/// SharedPreferences key: the families last picked in the editor toolbar's
/// Font menu, most recent first. Kept out of `AppSettings` on purpose — it is
/// a record of use, not a preference the dialog edits, so the Preferences
/// dialog's Cancel must not roll it back.
const String kRecentEditorFontsKey = 'editor_recent_fonts';

/// The families last picked in the editor toolbar's Font menu, most recent
/// first, at most [kMaxRecentEditorFonts]. Per device, like every preference.
final recentEditorFontsProvider =
    NotifierProvider<RecentEditorFontsNotifier, List<String>>(
        RecentEditorFontsNotifier.new);

class RecentEditorFontsNotifier extends Notifier<List<String>> {
  @override
  List<String> build() {
    _load();
    return const [];
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(kRecentEditorFontsKey);
    // A font picked before the read came back stays in front of it.
    if (stored != null) state = _merge([...state, ...stored]);
  }

  /// Puts [family] first.
  Future<void> used(String family) async {
    if (family.isEmpty) return;
    if (state.isNotEmpty && state.first == family) return;
    state = _merge([family, ...state]);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(kRecentEditorFontsKey, state);
  }

  static List<String> _merge(List<String> families) =>
      <String>{...families}.take(kMaxRecentEditorFonts).toList();
}
