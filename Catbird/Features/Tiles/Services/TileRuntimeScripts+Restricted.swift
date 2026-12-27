extension TileRuntimeScripts {
  /// Reports, once, that the tile reached for a feature Lockdown Mode removed, so the
  /// host can say why part of the tile may be missing. Where the features exist, this
  /// changes nothing.
  static let restrictedFeatureReportJS = """
    var reportedRestriction = false;
    function reportRestriction() {
      if (reportedRestriction) { return; }
      reportedRestriction = postToHost({ protocol: 'restricted', kind: 'used' });
    }
    ['WebAssembly', 'indexedDB', 'AudioContext'].forEach(function (name) {
      if (typeof globalThis[name] !== 'undefined') { return; }
      try {
        defineProp(globalThis, name, {
          configurable: true, enumerable: false,
          get: function () { reportRestriction(); return undefined; },
          set: function (value) { defineProp(globalThis, name, { value: value, writable: true, configurable: true }); }
        });
      } catch (_) {}
    });
    try {
      var canvasProto = typeof HTMLCanvasElement !== 'undefined' ? HTMLCanvasElement.prototype : null;
      var nativeGetContext = canvasProto && canvasProto.getContext;
      if (nativeGetContext) {
        canvasProto.getContext = function getContext(type) {
          var context = nativeGetContext.apply(this, arguments);
          if (!context && /^(webgl2?|experimental-webgl)$/.test(String(type))) { reportRestriction(); }
          return context;
        };
      }
    } catch (_) {}
    """
}
