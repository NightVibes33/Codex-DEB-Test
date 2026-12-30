(() => {
  let changed = [];
  let enabled = true;
  function apply() {
    if (!enabled) return;
    for (const view of views("SBSystemApertureContainerView")) {
      if (view.isHidden()) continue;
      if (!changed.includes(view)) {
        whenGone(view, "setHidden:", 0);
        changed.push(view);
      }
      view.setHidden_(true);
    }
  }
  onSwitch(on => {
    enabled = on;
    if (on) return apply();
    for (const view of changed) view.setHidden_(false);
    changed = [];
  });
  apply();
  every(2, apply);
})();
