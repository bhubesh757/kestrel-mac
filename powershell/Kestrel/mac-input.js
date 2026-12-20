// Mouse input and accessibility lookups for Kestrel's PowerShell version (JavaScript for Automation).
// Run as: osascript -l JavaScript mac-input.js <command> <args...>
//   move X Y | click X Y BUTTON COUNT | drag X1 Y1 X2 Y2 | scroll X Y DX DY | key CODE FLAGS | type TEXT
//   bounds | element X Y | focused | trusted
// Coordinates are global screen points (origin top-left of the main display).
ObjC.import('CoreGraphics');
ObjC.import('ApplicationServices');
ObjC.import('Foundation');
ObjC.import('AppKit');

function pt(x, y) { return $.CGPointMake(Number(x), Number(y)); }
function post(e) { $.CGEventPost($.kCGHIDEventTap, e); }
function sleep(ms) { delay(ms / 1000); }

function mouse(type, x, y, button, clickState) {
  const e = $.CGEventCreateMouseEvent(null, type, pt(x, y), button);
  if (clickState) { $.CGEventSetIntegerValueField(e, $.kCGMouseEventClickState, clickState); }
  post(e);
}

function axString(el, attr) {
  try {
    const out = Ref();
    if ($.AXUIElementCopyAttributeValue(el, $(attr), out) !== 0) { return null; }
    const obj = ObjC.castRefToObject(out[0]);
    const s = ObjC.unwrap(obj);
    return typeof s === 'string' ? s : null;
  } catch (e) { return null; }
}

function axElement(el, attr) {
  try {
    const out = Ref();
    if ($.AXUIElementCopyAttributeValue(el, $(attr), out) !== 0) { return null; }
    return out[0];
  } catch (e) { return null; }
}

function describe(el) {
  if (!el) { return null; }
  const role = axString(el, 'AXRole') || '';
  const subrole = axString(el, 'AXSubrole');
  const secure = role === 'AXSecureTextField' || subrole === 'AXSecureTextField';
  let name = '';
  for (const a of ['AXTitle', 'AXDescription', 'AXPlaceholderValue', 'AXHelp']) {
    const v = axString(el, a);
    if (v && v.trim()) { name = v; break; }
  }
  if (!name && !secure) { name = axString(el, 'AXValue') || ''; }  // never read a password value
  return { role: role, subrole: subrole, name: name.slice(0, 200), secure: secure };
}

function run(argv) {
  const cmd = argv[0];
  const a = argv.slice(1).map(Number);
  const L = $.kCGMouseButtonLeft;
  switch (cmd) {
    case 'trusted':
      return String($.AXIsProcessTrusted());
    case 'bounds': {
      const b = $.CGDisplayBounds($.CGMainDisplayID());
      return JSON.stringify({ x: b.origin.x, y: b.origin.y, w: b.size.width, h: b.size.height });
    }
    case 'move':
      mouse($.kCGEventMouseMoved, a[0], a[1], L);
      return 'ok';
    case 'click': {
      const button = argv[3] || 'left';
      const count = Math.max(1, Math.min(3, Number(argv[4] || 1)));
      const map = {
        left: [$.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp, $.kCGMouseButtonLeft],
        right: [$.kCGEventRightMouseDown, $.kCGEventRightMouseUp, $.kCGMouseButtonRight],
        middle: [$.kCGEventOtherMouseDown, $.kCGEventOtherMouseUp, $.kCGMouseButtonCenter],
      }[button];
      mouse($.kCGEventMouseMoved, a[0], a[1], map[2]);
      sleep(40);
      for (let i = 1; i <= count; i++) {
        mouse(map[0], a[0], a[1], map[2], i);
        mouse(map[1], a[0], a[1], map[2], i);
        sleep(45);
      }
      return 'ok';
    }
    case 'drag': {
      mouse($.kCGEventMouseMoved, a[0], a[1], L);
      mouse($.kCGEventLeftMouseDown, a[0], a[1], L);
      sleep(80);
      for (let i = 1; i <= 16; i++) {
        const t = i / 16;
        mouse($.kCGEventLeftMouseDragged, a[0] + (a[2] - a[0]) * t, a[1] + (a[3] - a[1]) * t, L);
        sleep(15);
      }
      mouse($.kCGEventLeftMouseUp, a[2], a[3], L);
      return 'ok';
    }
    case 'scroll': {
      mouse($.kCGEventMouseMoved, a[0], a[1], L);
      // Whole numbers only, so the loop below always reaches zero.
      let dx = Math.trunc(a[2]) || 0, dy = Math.trunc(a[3]) || 0;
      while (dx !== 0 || dy !== 0) {
        const sx = Math.max(-120, Math.min(120, dx));
        const sy = Math.max(-120, Math.min(120, dy));
        post($.CGEventCreateScrollWheelEvent2(null, $.kCGScrollEventUnitPixel, 2, -sy, -sx, 0));
        dx -= sx; dy -= sy;
        sleep(16);
      }
      return 'ok';
    }
    case 'key': {
      for (const down of [true, false]) {
        const e = $.CGEventCreateKeyboardEvent(null, a[0], down);
        $.CGEventSetFlags(e, a[1]);
        post(e);
        sleep(20);
      }
      return 'ok';
    }
    case 'type': {
      // The text arrives as an argument (never spliced into script source). One line, no line breaks.
      Application('System Events').keystroke(String(argv[1] || ''));
      return 'ok';
    }
    case 'element': {
      const sys = $.AXUIElementCreateSystemWide();
      const out = Ref();
      if ($.AXUIElementCopyElementAtPosition(sys, a[0], a[1], out) !== 0) { return 'null'; }
      let el = out[0];
      const named = ['AXButton', 'AXLink', 'AXMenuItem', 'AXCheckBox', 'AXRadioButton', 'AXPopUpButton',
        'AXMenuButton', 'AXStaticText', 'AXImage'];
      for (let i = 0; i < 4 && el; i++) {
        const d = describe(el);
        if (d && d.name && named.indexOf(d.role) >= 0) { return JSON.stringify(d); }
        el = axElement(el, 'AXParent');
      }
      return 'null';
    }
    case 'focused': {
      const app = $.NSWorkspace.sharedWorkspace.frontmostApplication;
      const ax = $.AXUIElementCreateApplication(app.processIdentifier);
      const el = axElement(ax, 'AXFocusedUIElement');
      return JSON.stringify(describe(el));
    }
    default:
      throw new Error('unknown command ' + cmd);
  }
}
