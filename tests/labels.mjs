const nodes = {
  quoted: 'Dispatch (v2) [async]',
  apostrophe: "Check client's ETag",
  quoteEntity: 'Set #quot;ready#quot;',
  numeric: 'Retry #60; 5 times',
  html: 'Read &amp; write',
  escaped: 'Latency &lt; 20 ms',
  bold: '`Deploy **canary**`',
  italic: '`Start *worker*`',
  literal: 'Run **tests**',
  identifier: '`Read job_id`',
  long: 'Validate the incoming payment request before forwarding it to the settlement service',
  richLong: '`Validate the **incoming** payment request before forwarding it to the settlement service`',
  token: 'com.example.infrastructure.events.PaymentSettlementRequested',
  accents: 'Réessayer après échec',
  japanese: '注文を確認',
  emoji: '✅ Build passed',
  escapedBreak: 'Escape &lt;br&gt;',
  repeated: 'Read<br><br>Write',
  uppercase: 'Cache<BR />miss',
  break: 'Load config<br/>Start server',
  newline: 'Load config\nStart server',
  richLines: '`**Build**\n*Test*`',
};
export const labels = Object.fromEntries(Object.entries(nodes).map(([id, text]) =>
  [id, `flowchart LR\nA["${text}"] --> B[Done]`],
));
labels.edge = 'flowchart TD\nA -->|Retry<br/>after 5s| B';
labels.unquoted = 'flowchart TD\nA[Pull<br>request] --> B';
