// Magma Extension — 광고 숨기기
// Better Magma(크롬 확장)가 하던 것과 같은 방식을 이 확장 안에서 직접 한다. 페이지가 시작되기 전에 실행돼야 한다
// (크롬 확장: document_start / 데스크톱 앱: 실행기가 '새 문서마다 실행'으로 등록).
//  1) 광고 칸 크기를 묻는 함수가 0을 돌려주게 해서 화면 배치에 광고 자리가 생기지 않게 한다
//  2) '광고 차단 감지' 값·경고·강제 조치가 동작하지 않게 한다
//  3) 그래도 남은 광고 칸(editor-box 안의 낯선 칸)은 1초마다 찾아 그림판 뒤로 보낸다(z-index -1)
// 그림·레이어·선택에는 손대지 않는다. Window 메뉴 → '광고 숨기기'로 켜고 끈다(기본은 켜짐, 끄면 '0' 저장, 새로고침 후 적용).
(function () {
  'use strict';
  if (window.__mwAdblock) return;
  let on = true;
  try { on = localStorage.getItem('magmaWand.adblock') !== '0'; } catch (e) { /* 저장소를 못 읽으면 켬 */ }
  window.__mwAdblock = { on, version: 2 };
  if (!on) return;

  // ---- 1) 광고 크기 = 0 ----
  // 어떤 객체에든 이 이름의 함수가 들어오는 순간, 항상 0을 돌려주는 함수로 바꿔 둔다
  for (const name of ['getHorizontalAdHeight', 'getVerticalAdWidth']) {
    const zero = () => 0;
    Object.defineProperty(Object.prototype, name, {
      configurable: true,
      get() { return zero; },
      set() { Object.defineProperty(this, name, { value: zero, writable: true, configurable: true }); },
    });
  }

  // ---- 2) 광고 차단 감지 끄기 ----
  const resolved = () => Promise.resolve();
  const hookInstance = (obj) => {
    if (obj.__mwAdHooked) return;
    Object.defineProperty(obj, '__mwAdHooked', { value: true, configurable: true });
    Object.defineProperty(obj, 'onAdblockDetected', { value: function () { }, writable: true, configurable: true });
    Object.defineProperty(obj, 'applyHardEnforcement', { value: resolved, writable: true, configurable: true });
  };
  for (const name of ['_adblockDetected', '_cosmeticAdblockConfirmed', 'splashScreenService', 'adsRpc']) {
    Object.defineProperty(Object.prototype, name, {
      configurable: true,
      get() { return undefined; },
      set(v) {
        if (v && name === 'splashScreenService') {
          const open = v.openSplashScreen;
          v.openSplashScreen = function (id, ...rest) { // 2번 = 광고 차단 안내 화면
            if (id === 2) return Promise.resolve();
            return open ? open.call(this, id, ...rest) : Promise.resolve();
          };
        }
        if (v && name === 'adsRpc') v.adblockEnforcementWarning = resolved;
        hookInstance(this);
        // 감지 결과를 담는 값(신호 함수)은 무엇을 넣든 '감지 안 됨'으로
        if (typeof v === 'function' && typeof v.set === 'function') {
          const set = v.set;
          v.set = function (val) { return set.call(this, typeof val === 'boolean' ? false : undefined); };
        }
        Object.defineProperty(this, name, { value: v, writable: true, configurable: true, enumerable: true });
      },
    });
  }

  // ---- 3) 남은 광고 칸을 그림판 뒤로 ----
  const KNOWN = new Set(['editor', 'editor-top', 'editor-left', 'editor-right', 'editor-inner-bottom-1', 'editor-inner-bottom-2']);
  const BUCKETS = new Set(['bucket-editor-b', 'bucket-editor-r', 'bucket-editor-l', 'bucket-editor-t']);
  const AD_BUTTONS = new Set(['Remove ads', 'Eliminar anuncios', '删除广告', 'Privacy', 'Privacidad', '隐私']); // lang-ok: 광고 칸 표시 중 하나일 뿐(아래 표시들과 함께 봄)
  const isAd = (el) => {
    if (el.hasAttribute('consideradblockifmissing')) return true;
    for (const c of el.classList) if (BUCKETS.has(c)) return true;
    if (el.tagName === 'IMG' && el.src && el.src.includes('/assets/brand/magma/components/partnership-content')) return true;
    if (el.tagName === 'BUTTON' && (el.getAttribute('routerlink') === '/my/account/privacy' || AD_BUTTONS.has(el.textContent.trim()))) return true;
    for (const ch of el.children) if (isAd(ch)) return true;
    return false;
  };
  let box = null, ad = null;
  const alive = (el) => !!(el && el.isConnected);
  const find = () => {
    if (!alive(box)) box = document.querySelector('editor-box');
    if (!box) return;
    for (const ch of box.children) {
      if (ch.tagName !== 'DIV' || ch.classList.contains('mw-el')) continue; // 이 확장이 만든 칸(도킹 등)은 건너뜀
      if (![...ch.classList].some((c) => !KNOWN.has(c))) continue;
      if (isAd(ch)) ad = ch;
    }
  };
  setInterval(() => {
    if (!alive(ad)) find();
    if (alive(ad) && ad.style.zIndex !== '-1') ad.style.zIndex = '-1';
  }, 1000);
})();
