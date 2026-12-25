/**
 * Small helpers for Markdown reports built from outside data (upstream CSVs,
 * the FAA registry). Shared by the notable refresh and the registry drift
 * check, whose reports end up in GitHub issues and job summaries.
 */

/** Longest list a report table prints in full by default. */
export const REPORT_LIST_LIMIT = 60;

/** Free text from upstream or the registry, made safe for one line of a report or comment. */
export function oneLine(text: string): string {
  return (
    text
      .replace(/[\r\n`]+/g, " ")
      // An "@name" in a pull request body would notify a stranger on GitHub.
      .replace(/@/g, "(at)")
      .replace(/\*\//g, "")
      .trim()
  );
}

/** A Markdown table. Cells are community-edited text: none may plant HTML, a link or an image. */
export function table(head: string[], rows: string[][], limit = REPORT_LIST_LIMIT): string {
  const cell = (text: string) =>
    oneLine(text)
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/([\\\[\]|])/g, "\\$1");
  const shown = rows.slice(0, limit);
  const lines = [
    `| ${head.join(" | ")} |`,
    `|${head.map(() => "---").join("|")}|`,
    ...shown.map((r) => `| ${r.map(cell).join(" | ")} |`),
  ];
  if (rows.length > shown.length) lines.push("", `…and ${rows.length - shown.length} more.`);
  return lines.join("\n");
}
