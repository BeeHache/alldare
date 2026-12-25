/**
 * Standalone HTML Summary Dashboard Generator for k6
 * Produces an air-gapped, zero-CDN HTML dashboard with metric charts and threshold tables.
 */

export function generateHtmlReport(data, title = 'Harborline Platform — k6 Load Test Report') {
  const metrics = data.metrics;
  const timestamp = new Date().toISOString();

  const reqDuration = metrics.http_req_duration ? metrics.http_req_duration.values : {};
  const reqTotal = metrics.http_reqs ? metrics.http_reqs.values.count : 0;
  const reqRate = metrics.http_reqs ? metrics.http_reqs.values.rate.toFixed(1) : 0;
  const failRate = metrics.http_req_failed ? (metrics.http_req_failed.values.rate * 100).toFixed(2) : 0;
  const dataReceivedMB = metrics.data_received ? (metrics.data_received.values.count / (1024 * 1024)).toFixed(2) : 0;
  const vusMax = metrics.vus_max ? metrics.vus_max.values.max : (metrics.vus ? metrics.vus.values.max : 'N/A');

  // Evaluate thresholds pass/fail
  let thresholdsPassed = true;
  let thresholdRows = '';
  if (data.thresholds) {
    for (const [name, threshold] of Object.entries(data.thresholds)) {
      const ok = threshold.ok;
      if (!ok) thresholdsPassed = false;
      const statusBadge = ok
        ? '<span style="color:#10b981;font-weight:bold;">PASSED</span>'
        : '<span style="color:#ef4444;font-weight:bold;">FAILED</span>';
      thresholdRows += `
        <tr>
          <td style="padding:10px;border-bottom:1px solid #334155;font-family:monospace;">${name}</td>
          <td style="padding:10px;border-bottom:1px solid #334155;text-align:right;">${statusBadge}</td>
        </tr>`;
    }
  }

  const overallBadge = thresholdsPassed
    ? '<span style="background:#10b981;color:#fff;padding:6px 14px;border-radius:9999px;font-size:14px;font-weight:bold;">ALL THRESHOLDS PASSED</span>'
    : '<span style="background:#ef4444;color:#fff;padding:6px 14px;border-radius:9999px;font-size:14px;font-weight:bold;">THRESHOLD FAILURE</span>';

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${title}</title>
  <style>
    body { margin:0; padding:24px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif; background:#0f172a; color:#f8fafc; }
    .container { max-width:1100px; margin:0 auto; }
    .header { display:flex; justify-content:space-between; align-items:center; border-bottom:1px solid #334155; padding-bottom:20px; margin-bottom:28px; }
    .grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(220px, 1fr)); gap:16px; margin-bottom:28px; }
    .card { background:#1e293b; padding:20px; border-radius:12px; border:1px solid #334155; }
    .card-title { font-size:12px; text-transform:uppercase; letter-spacing:0.05em; color:#94a3b8; margin-bottom:8px; }
    .card-value { font-size:28px; font-weight:bold; color:#38bdf8; }
    .card-sub { font-size:12px; color:#64748b; margin-top:4px; }
    .table-card { background:#1e293b; border-radius:12px; border:1px solid #334155; padding:20px; margin-bottom:28px; }
    table { width:100%; border-collapse:collapse; }
    th { text-align:left; padding:10px; border-bottom:2px solid #334155; color:#94a3b8; font-size:12px; text-transform:uppercase; }
    td { padding:10px; border-bottom:1px solid #334155; }
    .footer { text-align:center; color:#64748b; font-size:12px; margin-top:40px; }
  </style>
</head>
<body>
  <div class="container">
    <div class="header">
      <div>
        <h1 style="margin:0 0 6px 0; font-size:24px; color:#f8fafc;">${title}</h1>
        <div style="color:#94a3b8; font-size:13px;">Executed at: ${timestamp}</div>
      </div>
      <div>${overallBadge}</div>
    </div>

    <div class="grid">
      <div class="card">
        <div class="card-title">Total Requests</div>
        <div class="card-value">${reqTotal.toLocaleString()}</div>
        <div class="card-sub">${reqRate} req/sec throughput</div>
      </div>
      <div class="card">
        <div class="card-title">Peak Concurrency</div>
        <div class="card-value">${vusMax}</div>
        <div class="card-sub">Virtual Users (VUs)</div>
      </div>
      <div class="card">
        <div class="card-title">p95 Latency</div>
        <div class="card-value">${reqDuration['p(95)'] ? reqDuration['p(95)'].toFixed(1) + ' ms' : 'N/A'}</div>
        <div class="card-sub">p99: ${reqDuration['p(99)'] ? reqDuration['p(99)'].toFixed(1) + ' ms' : 'N/A'} | avg: ${reqDuration.avg ? reqDuration.avg.toFixed(1) + ' ms' : 'N/A'}</div>
      </div>
      <div class="card">
        <div class="card-title">Failure Rate</div>
        <div class="card-value" style="color:${failRate > 1.0 ? '#ef4444' : '#10b981'};">${failRate}%</div>
        <div class="card-sub">Data transferred: ${dataReceivedMB} MB</div>
      </div>
    </div>

    <div class="table-card">
      <h2 style="font-size:16px; margin:0 0 16px 0; color:#f8fafc;">HTTP Request Duration Breakdown</h2>
      <table>
        <thead>
          <tr>
            <th>Metric</th>
            <th style="text-align:right;">Duration</th>
          </tr>
        </thead>
        <tbody>
          <tr><td>Minimum</td><td style="text-align:right;font-family:monospace;">${reqDuration.min ? reqDuration.min.toFixed(1) + ' ms' : 'N/A'}</td></tr>
          <tr><td>Median (p50)</td><td style="text-align:right;font-family:monospace;">${reqDuration.med ? reqDuration.med.toFixed(1) + ' ms' : 'N/A'}</td></tr>
          <tr><td>Average</td><td style="text-align:right;font-family:monospace;">${reqDuration.avg ? reqDuration.avg.toFixed(1) + ' ms' : 'N/A'}</td></tr>
          <tr><td>p90</td><td style="text-align:right;font-family:monospace;">${reqDuration['p(90)'] ? reqDuration['p(90)'].toFixed(1) + ' ms' : 'N/A'}</td></tr>
          <tr><td>p95</td><td style="text-align:right;font-family:monospace;font-weight:bold;color:#38bdf8;">${reqDuration['p(95)'] ? reqDuration['p(95)'].toFixed(1) + ' ms' : 'N/A'}</td></tr>
          <tr><td>p99</td><td style="text-align:right;font-family:monospace;font-weight:bold;color:#a855f7;">${reqDuration['p(99)'] ? reqDuration['p(99)'].toFixed(1) + ' ms' : 'N/A'}</td></tr>
          <tr><td>Maximum</td><td style="text-align:right;font-family:monospace;">${reqDuration.max ? reqDuration.max.toFixed(1) + ' ms' : 'N/A'}</td></tr>
        </tbody>
      </table>
    </div>

    ${thresholdRows ? `
    <div class="table-card">
      <h2 style="font-size:16px; margin:0 0 16px 0; color:#f8fafc;">SLO Threshold Verifications</h2>
      <table>
        <thead>
          <tr>
            <th>Rule Specification</th>
            <th style="text-align:right;">Status</th>
          </tr>
        </thead>
        <tbody>
          ${thresholdRows}
        </tbody>
      </table>
    </div>` : ''}

    <div class="footer">
      Harborline Platform Performance Testing • Powered by Grafana k6 • Ephemeral DigitalOcean Staging
    </div>
  </div>
</body>
</html>`;
}
