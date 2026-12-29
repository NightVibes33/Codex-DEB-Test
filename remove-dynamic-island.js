// RemoveDynamicIsland.session.js
// Lara f2 RepoTweaks / SpringBoard runtime tweak.
// Session-only: no plist, preference, or NSUserDefaults is read or written.
// Stop the tweak or respring to return to the normal Dynamic Island.

(() => {
  // Lara returns native pointers and integer results as hexadecimal strings.
  // Convert them before testing truthiness or comparing counts.
  function nativeNumber(value) {
    if (typeof value === "number") return value;
    if (typeof value !== "string") return 0;

    var text = value.toLowerCase();
    if (text.indexOf("0x") === 0) {
      return parseInt(text.substring(2), 16) || 0;
    }

    return parseInt(text, 10) || 0;
  }

  function hasPointer(value) {
    return nativeNumber(value) !== 0;
  }

  var uiClass = r_class("UIApplication");
  if (!hasPointer(uiClass)) {
    log("[RemoveDI] UIApplication class unavailable");
    return;
  }

  var app = r_msg2_main(uiClass, "sharedApplication");
  if (!hasPointer(app)) {
    log("[RemoveDI] UIApplication instance unavailable");
    return;
  }

  var classNames = [
    "SBSystemApertureWindow",
    "SBSystemApertureContainerView",
    "_SBGainMapView",
    "_SBSystemApertureGainMapView",
    "_SBSystemApertureMagiciansCurtainView",
    "_SBSystemApertureContainerViewContentView"
  ];

  var targetClasses = [];

  for (var i = 0; i < classNames.length; i++) {
    var cls = r_class(classNames[i]);
    if (hasPointer(cls)) targetClasses.push(cls);
  }

  if (targetClasses.length === 0) {
    log("[RemoveDI] No Dynamic Island view classes found");
    return;
  }

  var logged = false;

  function isTarget(view) {
    if (!hasPointer(view)) return false;

    for (var i = 0; i < targetClasses.length; i++) {
      var matches = r_msg2_main(view, "isKindOfClass:", targetClasses[i]);
      if (nativeNumber(matches) !== 0) return true;
    }

    return false;
  }

  function hide(view) {
    if (!hasPointer(view) || !isTarget(view)) return false;

    // Lara's bridge converts booleans to zero; pass 1 explicitly for YES.
    if (r_responds(view, "setHidden:")) {
      r_msg2_main(view, "setHidden:", 1);
    }

    if (r_responds(view, "setUserInteractionEnabled:")) {
      r_msg2_main(view, "setUserInteractionEnabled:", 0);
    }

    return true;
  }

  function scan(view, depth, state) {
    if (!hasPointer(view) || depth > 18 || state.budget <= 0) return;

    state.budget--;

    if (hide(view)) {
      state.found = true;
      return;
    }

    if (!r_responds(view, "subviews")) return;

    var children = r_msg2_main(view, "subviews");
    if (!hasPointer(children)) return;

    var count = nativeNumber(r_msg2_main(children, "count"));
    if (count > 256) count = 256;

    for (var i = 0; i < count && state.budget > 0; i++) {
      var child = r_msg2_main(children, "objectAtIndex:", i);
      scan(child, depth + 1, state);
    }
  }

  function apply() {
    var windows = r_msg2_main(app, "windows");
    if (!hasPointer(windows)) return;

    var count = nativeNumber(r_msg2_main(windows, "count"));
    var found = false;

    for (var i = 0; i < count; i++) {
      var window = r_msg2_main(windows, "objectAtIndex:", i);
      if (hide(window)) found = true;
    }

    if (!found) {
      var state = {
        budget: 2500,
        found: false
      };

      for (var j = 0; j < count && state.budget > 0; j++) {
        var root = r_msg2_main(windows, "objectAtIndex:", j);
        scan(root, 0, state);
      }

      found = state.found;
    }

    if (found && !logged) {
      log("[RemoveDI] Dynamic Island hidden in memory");
      logged = true;
    }
  }

  apply();

  // Reapply when SpringBoard recreates or relays out the Island views.
  setInterval(apply, 100);
})();
