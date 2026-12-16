(function () {
  function go(id) {
    if (!id || id === "top") {
      window.scrollTo(0, 0);
      return;
    }
    var el = document.getElementById(id);
    if (!el) return;
    el.scrollIntoView({ block: "start" });
  }

  document.addEventListener("click", function (event) {
    var link = event.target.closest("a[href^='#']");
    if (!link) return;
    var id = link.getAttribute("href").slice(1);
    if (id !== "top" && !document.getElementById(id)) return;
    event.preventDefault();
    if (location.hash !== "#" + id) history.pushState(null, "", "#" + id);
    go(id);
  });

  window.addEventListener("pageshow", function () {
    go(location.hash.replace(/^#/, ""));
  });
})();
