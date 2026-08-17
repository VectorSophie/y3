import { describe, expect, it } from "vitest";
import { buildShareUrl, extractSourceFromSearch } from "../src/web/permalink";

describe("permalink", () => {
  it("builds a share URL with the source in the src query param", () => {
    const result = buildShareUrl("https://example.com/y3/", "값은 1이다");
    const url = new URL(result);
    expect(url.origin + url.pathname).toBe("https://example.com/y3/");
    expect(url.searchParams.get("src")).toBe("값은 1이다");
  });

  it("preserves other existing query params", () => {
    const result = buildShareUrl("https://example.com/y3/?theme=dark", "출력은 값이다");
    const url = new URL(result);
    expect(url.searchParams.get("theme")).toBe("dark");
    expect(url.searchParams.get("src")).toBe("출력은 값이다");
  });

  it("extracts source from a query string", () => {
    const search = "?src=%EA%B0%92%EC%9D%80%201%EC%9D%B4%EB%8B%A4";
    expect(extractSourceFromSearch(search)).toBe("값은 1이다");
  });

  it("returns null when no src param is present", () => {
    expect(extractSourceFromSearch("")).toBeNull();
  });
});
