// SceneScript layer configuration, dynamic model data and script-owned layer lifetimes.
#pragma once

namespace wallpaper::script_library
{

inline constexpr char kLayerCreation[] = R"JS(
// What each forwarded text-layer key is converted to (R58, R129); order is not significant.
var TEXT_KEY_KINDS = {
  font: 'text', horizontalalign: 'text', verticalalign: 'text', anchor: 'text',
  pointsize: 'number', padding: 'number', maxwidth: 'number', maxrows: 'number',
  alpha: 'number', brightness: 'number',
  limitwidth: 'flag', limitrows: 'flag', limituseellipsis: 'flag', perspective: 'flag',
  color: 'vec3', size: 'vec2'
};
var TEXT_CONVERTERS = {
  text: function (v) { return String(v); },
  number: finiteNumber,
  flag: function (v) { return !!v; },
  vec3: function (v) { return vec3Parts(v).join(' '); },
  vec2: function (v) { return vec2Parts(v).join(' '); }
};
// Unwrap scene-file values and normalize vector arrays only at creation.
function unwrapped(value) {
  if (value === null || typeof value !== 'object') return value;
  if (isVecLike(value) || Array.isArray(value)) return value;
  return 'value' in value ? value.value : value;
}
function creationValue(value) {
  var raw = unwrapped(value);
  if (!Array.isArray(raw)) return raw;
  return { x: raw[0], y: raw[1], z: raw[2] };
}
function textConfig(cfg) {
  var body = unwrapped(cfg.text);
  var out = { visible: true, text: body === undefined || body === null ? '' : String(body) };
  Object.keys(TEXT_KEY_KINDS).forEach(function (key) {
    var raw = creationValue(cfg[key]);
    if (raw === undefined || raw === null) return;
    var converted = TEXT_CONVERTERS[TEXT_KEY_KINDS[key]](raw);
    if (converted !== undefined) out[key] = converted;
  });
  return JSON.stringify(out);
}

// The layer a `parent` option names (a layer object, its name, or an object with a
// name), or undefined.
function parentKeyOf(parent) {
  if (typeof parent === 'string') return n.resolve(parent);
  if (parent === null || typeof parent !== 'object') return undefined;
  if (parent[KEY] !== undefined) return parent[KEY].key;
  return typeof parent.name === 'string' ? n.resolve(parent.name) : undefined;
}
// Options that do not depend on one another: each is the layer member of that name.
// `angles` is not: the configuration is read like an object in scene.json
// (0x1401C1430), so its angles are radians, while the member is in degrees.
var INDEPENDENT_OPTIONS = ['parallaxDepth', 'origin', 'scale', 'color', 'alpha', 'visible',
                           'alignment'];
var PLACED_OPTIONS = ['parallaxDepth', 'color', 'alpha', 'visible', 'alignment'];
function applyParent(key, parent) {
  var target = parentKeyOf(parent);
  if (target === undefined || target === key) return;
  if (n.hasNode(target)) n.setParent(key, target, -1, false);
}
function applySize(key, size, solid) {
  if (size == null) return;
  var extent = vec2Parts(creationValue(size));
  if (!n.setSize(key, extent[0], extent[1]) && solid)
    throw new Error('Unable to resize solid layer');
}
function applyCreateOptions(layer, cfg, placed, solid) {
  var st = layer[KEY];
  // The parent comes first so placement options are relative to it.
  if (!placed) applyParent(st.key, cfg.parent);
  if (cfg.name != null) n.renameLayer(st.key, String(cfg.name));
  applySize(st.key, cfg.size, solid);
  (placed ? PLACED_OPTIONS : INDEPENDENT_OPTIONS).forEach(function (member) {
    var value = creationValue(cfg[member]);
    if (value != null) layer[member] = value;
  });
  var angles = placed ? undefined : creationValue(cfg.angles);
  if (angles != null) {
    var turn = vec3Parts(angles);
    n.setRotation(st.key, turn[0], turn[1], turn[2]);
  }
  // Recorded once everything else has taken effect.
  layer.originalOrigin = layer.origin;
}

var modelDataKeys = new WeakMap();
var modelDataSecret = {};
function applyModelData(configuration) {
  var token = modelDataKeys.get(this);
  if (token === undefined) throw new TypeError('Invalid ModelData receiver');
  n.modelDataUpdate(token, configuration, false);
}
function replaceModelData(configuration) {
  var token = modelDataKeys.get(this);
  if (token === undefined) throw new TypeError('Invalid ModelData receiver');
  n.modelDataUpdate(token, configuration, true);
}
class IModelData {
  static POSITION = 'position';
  static NORMAL = 'normal';
  static TANGENT_SIGNED = 'tangentSigned';
  static UV = 'uv';
  static COLOR = 'color';
  constructor(token, secret) {
    if (secret !== modelDataSecret) return;
    modelDataKeys.set(this, token);
    Object.defineProperty(this, '__modelDataToken', {value:token});
    Object.defineProperties(this, {
      applyData: {value:applyModelData, enumerable:true, writable:true, configurable:true},
      replaceData: {value:replaceModelData, enumerable:true, writable:true, configurable:true}
    });
  }
  toConfigString() { return this.__modelDataToken; }
}
G.IModelData = IModelData;
// Shared timers and listeners keep their own timeout and retry rules.
function directModelOwner() {
  if (activeSharedCallback || !activeProgram) return undefined;
  return activeProgram.id;
}
function createModelData(configuration) {
  var token = n.modelDataCreate(configuration, directModelOwner());
  if (token === undefined) return undefined;
  try { return new IModelData(token, modelDataSecret); }
  catch (error) { n.modelDataDestroy(token); throw error; }
}

var solidLayerModel = 'models/util/solidlayer.json';
function solidConfiguration(cfg) {
  if (cfg.color == null) throw new Error('Unable to create layer: missing color');
  for (const type of ['particle', 'light', 'sprite', 'camera', 'sound']) {
    if (cfg[type] != null) throw new Error('Unable to create layer: ' + type);
  }
  // Read the authored getters before attaching anything to the scene.
  var values = {};
  for (const key of ['name', 'size', 'parent', 'origin', 'scale', 'angles', ...PLACED_OPTIONS])
    values[key] = cfg[key];
  return values;
}
function modelToken(supplied) {
  if (typeof supplied === 'number') return supplied;
  if (supplied && typeof supplied.toConfigString === 'function') return supplied.toConfigString();
}
function createModelLayer(supplied, options, creatorKey) {
  var token = modelToken(supplied);
  if (typeof token !== 'number') throw new Error('Unable to create model layer');
  var key = n.modelDataLayer(token, creatorKey, !!options.perspective,
    options.castshadow === undefined || !!options.castshadow,
    options.solid === undefined || !!options.solid, !!options.disablepropagation,
    options.reflected !== false);
  if (!key) throw new Error('Unable to create model layer');
  return key;
}
function templateLayer(template, creatorKey, workshopId, options, solid) {
  var item = workshopId === undefined ? '' : String(workshopId);
  var key = n.createFromTemplate(template, creatorKey, item, parentKeyOf(options.parent) || '',
    ...placementLanes(options.origin), ...placementLanes(options.scale), ...placementLanes(options.angles), solid);
  if (!key) throw new Error('Unable to create layer: ' + template);
  var layer = layerFor(key);
  try {
    layer.template = template;
    applyCreateOptions(layer, options, true, solid);
    return layer;
  } catch (error) {
    destroyLayer(layer);
    throw error;
  }
}
G.IScene = Object.freeze({ BEFORE: 'before', AFTER: 'after' });
function insertionIndex(index, creatorKey) {
  if (index === undefined) return -1;
  if (typeof index === 'number' && Number.isFinite(index)) return Math.floor(index);
  if (index !== 'before' && index !== 'after') return null;
  const owner = n.layerIndex(creatorKey);
  if (owner < 0) return null;
  return index === 'after' ? owner + 1 : owner;
}
function createLayer(cfg, creatorKey, workshopId, index) {
  const at = insertionIndex(index, creatorKey);
  if (at === null) return null;
  const made = makeLayer(cfg, creatorKey, workshopId);
  if (!made || at < 0) return made;
  // The runtime resolves relative positions after all getters have run.
  const anchor = typeof index === 'string' ? creatorKey : '';
  n.sortLayer(keyOf(made), at, anchor, index === 'after');
  return made;
}
function makeLayer(cfg, creatorKey, workshopId) {
  if (cfg === undefined) return templateLayer(solidLayerModel, creatorKey, workshopId, {}, true);
  if (typeof cfg === 'string') return templateLayer(cfg, creatorKey, workshopId, {}, false);
  if (cfg === null || typeof cfg !== 'object') throw new Error('Unable to create layer: ' + String(cfg));
  if (modelDataKeys.has(cfg)) cfg = { model: modelDataKeys.get(cfg) };
  return layerFromOptions(cfg, creatorKey, workshopId);
}

function soundFile(path) {
  return typeof path === 'string' && path.length > 0;
}
function soundLayer(cfg) {
  const files = cfg.sound;
  if (!Array.isArray(files) || !files.length) return null;
  if (!files.every(soundFile)) return null;
  const options = { sound: files };
  for (const key of ['playbackmode', 'mintime', 'maxtime', 'volume', 'muted', 'startsilent',
                     'muteineditor', 'spatialization', 'attenuation', 'mindistance'])
    options[key] = unwrapped(cfg[key]);
  const key = n.createSound(JSON.stringify(options));
  if (!key) return null;
  try {
    return configuredLayer(key, cfg);
  } catch (error) {
    destroyLayer(layerFor(key));
    throw error;
  }
}

function layerFromOptions(cfg, creatorKey, workshopId) {
  if (cfg.model != null) return configuredLayer(createModelLayer(cfg.model, cfg, creatorKey), cfg);
  if (cfg.image != null) return templateLayer(String(cfg.image), creatorKey, workshopId, cfg, false);
  if (cfg.sound != null) return soundLayer(cfg);
  if (cfg.text === undefined) return templateLayer(solidLayerModel, creatorKey, workshopId, solidConfiguration(cfg), true);
  var key = n.createText(textConfig(cfg), creatorKey);
  if (!key) throw new Error('Unable to create text layer');
  return configuredLayer(key, cfg);
}

function configuredLayer(key, cfg) {
  var layer = layerFor(key);
  applyCreateOptions(layer, cfg, false);
  return layer;
}

function placementLanes(value) {
  value = creationValue(value);
  return value == null ? [undefined, undefined, undefined] : vec3Parts(value);
}

function destroyLayer(x) {
  var key = keyOf(x);
  var result = n.destroyLayer(key);
  if (!result[0]) return false;
  for (var i = 1; i < result.length; ++i) {
    var gone = result[i];
    layerCache.delete(gone);
    videoEndedListeners.delete(gone);
    var ids = animationIds.get(gone);
    if (ids !== undefined) {
      for (var j = 0; j < ids.length; ++j) { animationLayers.delete(ids[j]); endedListeners.delete(ids[j]); }
      animationIds.delete(gone);
    }
  }
  return true;
}

)JS";

} // namespace wallpaper::script_library
