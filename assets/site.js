// the site's only script: things rise into view, and the accent changes when you pick one
(function () {
  var io = 'IntersectionObserver' in window ? new IntersectionObserver(function (es) {
    es.forEach(function (e) { if (e.isIntersecting) { e.target.classList.add('seen'); io.unobserve(e.target); } });
  }, { rootMargin: '0px 0px -8% 0px' }) : null;
  document.addEventListener('DOMContentLoaded', function () {
    document.querySelectorAll('.rise').forEach(function (el) { io ? io.observe(el) : el.classList.add('seen'); });
    document.querySelectorAll('[data-pick]').forEach(function (b) {
      b.addEventListener('click', function () { document.documentElement.setAttribute('data-accent', b.getAttribute('data-pick')); });
    });
  });
})();
