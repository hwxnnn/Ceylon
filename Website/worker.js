import script from "./install.sh";

const repository = "https://github.com/hwxnnn/Ceylon";

export default {
  fetch(request) {
    if (!["GET", "HEAD"].includes(request.method)) {
      return new Response("Method not allowed\n", { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    switch (new URL(request.url).pathname) {
      case "/":
        return Response.redirect(repository, 302);
      case "/install.sh":
        return new Response(script, {
          headers: {
            "Content-Type": "text/plain; charset=utf-8",
            "Cache-Control": "no-cache",
            "X-Content-Type-Options": "nosniff",
          },
        });
      default:
        return new Response("Not found\n", { status: 404 });
    }
  },
};
