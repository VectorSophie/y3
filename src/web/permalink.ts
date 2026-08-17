export function buildShareUrl(currentUrl: string, source: string): string {
  const url = new URL(currentUrl);
  url.searchParams.set("src", source);
  return url.toString();
}

export function extractSourceFromSearch(search: string): string | null {
  const params = new URLSearchParams(search);
  return params.get("src");
}
