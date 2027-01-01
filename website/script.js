// Titanhub 官网 — 滚动渐入 + 卡片悬停倾斜/光晕（零依赖）
(function () {
  'use strict';

  var reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ─── 滚动渐入（IntersectionObserver）───
  var revealEls = document.querySelectorAll('.reveal');
  if (reduceMotion || !('IntersectionObserver' in window)) {
    revealEls.forEach(function (el) {
      el.classList.add('is-visible');
    });
  } else {
    var observer = new IntersectionObserver(
      function (entries) {
        entries.forEach(function (entry, i) {
          if (entry.isIntersecting) {
            // 同批进入的元素轻微错峰
            entry.target.style.transitionDelay = (i % 3) * 80 + 'ms';
            entry.target.classList.add('is-visible');
            observer.unobserve(entry.target);
          }
        });
      },
      { threshold: 0.12, rootMargin: '0px 0px -40px 0px' }
    );
    revealEls.forEach(function (el) {
      observer.observe(el);
    });
    document.documentElement.classList.add('js-reveal');
  }

  // ─── 卡片悬停倾斜 + 光晕跟随 ───
  if (!reduceMotion && window.matchMedia('(hover: hover)').matches) {
    var MAX_TILT = 5; // 度
    document.querySelectorAll('.tilt').forEach(function (card) {
      var raf = null;

      card.addEventListener('pointermove', function (e) {
        var rect = card.getBoundingClientRect();
        var px = (e.clientX - rect.left) / rect.width;
        var py = (e.clientY - rect.top) / rect.height;
        card.style.setProperty('--mx', px * 100 + '%');
        card.style.setProperty('--my', py * 100 + '%');
        if (raf) return;
        raf = requestAnimationFrame(function () {
          raf = null;
          var rx = (0.5 - py) * MAX_TILT * 2;
          var ry = (px - 0.5) * MAX_TILT * 2;
          card.style.transform =
            'perspective(900px) rotateX(' + rx.toFixed(2) + 'deg) rotateY(' + ry.toFixed(2) + 'deg) translateY(-2px)';
        });
      });

      card.addEventListener('pointerleave', function () {
        if (raf) {
          cancelAnimationFrame(raf);
          raf = null;
        }
        card.style.transform = '';
      });
    });
  }
})();
