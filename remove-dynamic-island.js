// RemoveDynamicIsland.session.js
// Session-only: run manually inside SpringBoard.
// No NSUserDefaults are read or written.

(() => {
  var uiClass = r_class("UIApplication");
  var app = uiClass
    ? r_msg2_main(uiClass, "sharedApplication")
    : 0;

  if (!app) {
    log("[RemoveDI] UIApplication unavailable");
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
    if (cls) targetClasses.push(cls);
  }

  if (targetClasses.length === 0) {
    log("[RemoveDI] No Dynamic Island classes found");
    return;
  }

  var logged = false;

  function isTarget(view) {
    for (var i = 0; i < targetClasses.length; i++) {
      if (r_msg2_main(view, "isKindOfClass:", targetClasses[i])) {
        return true;
      }
    }
    return false;
  }

  function hide(view) {
    if (!view || !isTarget(view)) return false;

    r_msg2_main(view, "setHidden:", true);

    if (r_responds(view, "setUserInteractionEnabled:")) {
      r_msg2_main(view, "setUserInteractionEnabled:", false);
    }

    return true;
  }

  function scan(view, depth, state) {
    if (!view || depth > 18 || state.budget <= 0) return;

    state.budget--;

    if (hide(view)) {
      state.found = true;
      return;
    }

    if (!r_responds(view, "subviews")) return;

    var children = r_msg2_main(view, "subviews");
    if (!children) return;

    var count = r_msg2_main(children, "count") || 0;
    if (count > 256) count = 256;

    for (var i = 0; i < count && state.budget > 0; i++) {
      var child = r_msg2_main(children, "objectAtIndex:", i);
      scan(child, depth + 1, state);
    }
  }

  function apply() {
    var windows = r_msg2_main(app, "windows");
    if (!windows) return;

    var count = r_msg2_main(windows, "count") || 0;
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

  // Reapply after SpringBoard creates or relays out Island views.
  setInterval(apply, 100);
})();
