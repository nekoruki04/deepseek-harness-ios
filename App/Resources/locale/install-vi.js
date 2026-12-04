/* dsh-ios: register a full Vietnamese language pack with the official locale runtime. */
(function () {
  if (window.__DSH_IOS_VI_HOOKED__) return;
  window.__DSH_IOS_VI_HOOKED__ = true;

  function installViPack(locale) {
    if (!locale || locale.__dshIosViInstalled) return;
    var pack = window.__DSH_IOS_VI_PACK__;
    if (!pack || !pack.namespaces) return;
    if (typeof locale.addLanguage === 'function') {
      try {
        locale.addLanguage({ id: 'vi', label: 'Tiếng Việt', fallback: 'en' });
      } catch (e) {}
    }
    var namespaces = pack.namespaces;
    for (var ns in namespaces) {
      if (!Object.prototype.hasOwnProperty.call(namespaces, ns)) continue;
      try {
        locale.register(ns, 'vi', namespaces[ns]);
      } catch (e) {}
    }
    if (typeof locale.resolveText === 'function' && pack.resolveText) {
      var origResolve = locale.resolveText.bind(locale);
      locale.resolveText = function (text) {
        var active = locale.getSnapshot ? locale.getSnapshot().active : null;
        if (active === 'vi' && text && typeof text === 'object') {
          if (typeof text.vi === 'string') return text.vi;
          if (typeof text.en === 'string' && Object.prototype.hasOwnProperty.call(pack.resolveText, text.en)) {
            return pack.resolveText[text.en];
          }
        }
        return origResolve(text);
      };
    }
    var pref = window.__DSH_IOS_LOCALE__ && window.__DSH_IOS_LOCALE__.preference;
    if ((pref === 'vi' || pref === 'en') && typeof locale.setLocale === 'function') {
      try { locale.setLocale(pref); } catch (e) {}
    }
    locale.__dshIosViInstalled = true;
  }

  function wrapRegistration(registration) {
    if (!registration || registration.__dshIosViWrapped) return registration;
    var id = String(registration.id || '');
    if (id.indexOf('@deepseek-ai/dsh-client-locale') === -1) return registration;
    var originalFactory = registration.factory;
    if (typeof originalFactory !== 'function') return registration;
    var wrapped = {};
    for (var key in registration) {
      if (Object.prototype.hasOwnProperty.call(registration, key)) wrapped[key] = registration[key];
    }
    wrapped.factory = function (require) {
      var exported = originalFactory(require);
      if (!exported || typeof exported.apply !== 'function') return exported;
      var originalApply = exported.apply;
      exported.apply = function (ctx) {
        var result = originalApply.apply(this, arguments);
        function finish() {
          if (ctx && ctx.locale) {
            try { installViPack(ctx.locale); } catch (e) { console.warn('dsh-ios vi pack', e); }
          }
        }
        if (result && typeof result.then === 'function') {
          return result.then(function (value) {
            finish();
            return value;
          });
        }
        finish();
        return result;
      };
      return exported;
    };
    wrapped.__dshIosViWrapped = true;
    return wrapped;
  }

  function wrapLoad(loader) {
    if (!loader || typeof loader.load !== 'function' || loader.__dshIosViLoadWrapped) return;
    var originalLoad = loader.load;
    loader.load = function (registration) {
      return originalLoad.call(this, wrapRegistration(registration));
    };
    loader.__dshIosViLoadWrapped = true;
  }

  function wrapLoader(loader) {
    if (!loader || typeof loader !== 'object') return loader;
    wrapLoad(loader);
    if (Array.isArray(loader.pendingQueue)) {
      for (var i = 0; i < loader.pendingQueue.length; i++) {
        loader.pendingQueue[i] = wrapRegistration(loader.pendingQueue[i]);
      }
    }
    if (typeof loader.create === 'function' && !loader.__dshIosViCreateWrapped) {
      var originalCreate = loader.create;
      loader.create = function (options) {
        if (options && Array.isArray(options.staticModules)) {
          options.staticModules = options.staticModules.map(wrapRegistration);
        }
        if (Array.isArray(loader.pendingQueue)) {
          for (var j = 0; j < loader.pendingQueue.length; j++) {
            loader.pendingQueue[j] = wrapRegistration(loader.pendingQueue[j]);
          }
        }
        var created = originalCreate.apply(this, arguments);
        wrapLoad(loader);
        return created;
      };
      loader.__dshIosViCreateWrapped = true;
    }
    return loader;
  }

  var current = window.__ModuleLoader__;
  try {
    Object.defineProperty(window, '__ModuleLoader__', {
      configurable: true,
      enumerable: true,
      get: function () { return current; },
      set: function (value) { current = wrapLoader(value); }
    });
  } catch (e) {
    current = wrapLoader(current);
  }
  if (current) current = wrapLoader(current);
})();
