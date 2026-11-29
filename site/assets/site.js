// The theme of the site: the visitor's own (light or dark), or the one they chose with the button.
(function () {
  var root = document.documentElement, key = "iris-theme";
  var saved; try { saved = localStorage.getItem(key); } catch (e) {}
  var dark = saved ? saved === "dark" : matchMedia("(prefers-color-scheme: dark)").matches;
  root.setAttribute("data-theme", dark ? "dark" : "light");
  document.addEventListener("DOMContentLoaded", function () {
    var b = document.querySelector(".theme");
    if (!b) return;
    var label = function () { b.textContent = root.getAttribute("data-theme") === "dark" ? "[ Day ]" : "[ Night ]"; };
    label();
    b.addEventListener("click", function () {
      var next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
      root.setAttribute("data-theme", next);
      try { localStorage.setItem(key, next); } catch (e) {}
      label();
      document.dispatchEvent(new Event("iris-theme"));
    });
  });
})();
