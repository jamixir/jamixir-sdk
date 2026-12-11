(() => {
  const csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content");

  const Hooks = {
    CopyText: {
      mounted() {
        this.el.addEventListener("click", () => {
          const text = this.el.dataset.copy || "";
          if (navigator.clipboard && text) {
            navigator.clipboard.writeText(text);
            const orig = this.el.textContent;
            this.el.textContent = "Copied!";
            setTimeout(() => { this.el.textContent = orig; }, 1400);
          }
        });
      }
    }
  };

  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    params: { _csrf_token: csrfToken },
    hooks: Hooks
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
})();
