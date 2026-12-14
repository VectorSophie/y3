import "./fonts.css";

export const UI = '"Pretendard Variable"';
export const MONO = '"Sarasa Mono K"';

// Canvas text does not wait for webfonts: load the faces (and Pretendard's subsets for
// these characters) before drawing, so nothing is drawn in a fallback face.
export function ensure(text: string, weights: readonly string[] = ["400", "500"]): Promise<unknown> {
  if (typeof document === "undefined") return Promise.resolve();
  return Promise.all([...weights.flatMap((w) => [document.fonts.load(`${w} 16px ${UI}`, text || "가"), document.fonts.load(`${w === "500" ? "400" : w} 16px ${MONO}`, text || "가")])]);
}
