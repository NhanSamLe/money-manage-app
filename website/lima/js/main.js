// LiMa landing page: theme toggle, screenshot carousel, scroll reveal, release link once LiMa ships.
(function () {
  'use strict';

  var root = document.documentElement;
  root.classList.add('js');

  // ---------- Theme ----------
  var media = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;
  function currentTheme() {
    var t = root.getAttribute('data-theme');
    if (t === 'light' || t === 'dark') return t;
    return media && media.matches ? 'dark' : 'light';
  }
  var toggle = document.getElementById('theme-toggle');
  if (toggle) {
    toggle.addEventListener('click', function () {
      var next = currentTheme() === 'dark' ? 'light' : 'dark';
      root.setAttribute('data-theme', next);
      try {
        localStorage.setItem('lima-theme', next);
      } catch (e) {
        /* storage unavailable: the choice lasts for this page view */
      }
    });
  }

  // ---------- Carousel ----------
  var carousels = document.querySelectorAll('[data-carousel]');
  for (var c = 0; c < carousels.length; c++) {
    (function (box) {
      var track = box.querySelector('[data-track]');
      var prev = box.querySelector('[data-prev]');
      var next = box.querySelector('[data-next]');
      if (!track) return;
      function step() {
        var item = track.querySelector('li');
        return item ? item.getBoundingClientRect().width + 24 : 260;
      }
      if (prev) prev.addEventListener('click', function () { track.scrollBy({ left: -step(), behavior: 'smooth' }); });
      if (next) next.addEventListener('click', function () { track.scrollBy({ left: step(), behavior: 'smooth' }); });
      track.addEventListener('keydown', function (e) {
        if (e.key === 'ArrowRight') track.scrollBy({ left: step(), behavior: 'smooth' });
        if (e.key === 'ArrowLeft') track.scrollBy({ left: -step(), behavior: 'smooth' });
      });
      track.setAttribute('tabindex', '0');
      track.setAttribute('aria-label', 'Ảnh màn hình LiMa, dùng phím mũi tên để xem tiếp');
    })(carousels[c]);
  }

  // ---------- Reveal on scroll ----------
  var items = document.querySelectorAll('.reveal');
  if ('IntersectionObserver' in window) {
    var io = new IntersectionObserver(
      function (entries) {
        entries.forEach(function (e) {
          if (e.isIntersecting) {
            e.target.classList.add('in');
            io.unobserve(e.target);
          }
        });
      },
      { rootMargin: '0px 0px -8% 0px', threshold: 0.08 }
    );
    for (var j = 0; j < items.length; j++) io.observe(items[j]);
  } else {
    for (var k = 0; k < items.length; k++) items[k].classList.add('in');
  }

  // ---------- Latest LiMa release (tag starts with "lima-v") ----------
  // Until LiMa ships, the buttons keep "Sắp phát hành" and point to the releases page.
  if (window.fetch) {
    fetch('https://api.github.com/repos/NhanSamLe/money-manage-app/releases?per_page=20', {
      headers: { Accept: 'application/vnd.github+json' }
    })
      .then(function (r) {
        return r.ok ? r.json() : null;
      })
      .then(function (list) {
        if (!list || !list.length) return;
        var rel = list.filter(function (x) {
          return /^lima-v/i.test(String(x.tag_name || ''));
        })[0];
        if (!rel) return;
        var version = String(rel.tag_name).replace(/^lima-v/i, '').split('+')[0];
        var apk = (rel.assets || []).filter(function (x) {
          return /\.apk$/i.test(x.name);
        })[0];
        var labels = document.querySelectorAll('[data-download-label]');
        for (var a = 0; a < labels.length; a++) labels[a].textContent = 'Tải APK ' + version;
        if (apk && /^https:\/\/github\.com\//.test(apk.browser_download_url)) {
          var links = document.querySelectorAll('[data-download]');
          for (var b = 0; b < links.length; b++) links[b].href = apk.browser_download_url;
        }
      })
      .catch(function () {
        /* keep the releases page link */
      });
  }
})();
