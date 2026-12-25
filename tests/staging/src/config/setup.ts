import dns from 'node:dns';

// Ensure custom DNS resolution for staging and cloud endpoints
// This prevents local stub resolver / ISP issues with newly propagated Cloudflare records
const originalLookup = dns.lookup;
dns.setServers(['1.1.1.1', '8.8.8.8']);

// @ts-expect-error - overload signature patching for node:dns
dns.lookup = (hostname: string, options: any, callback: any) => {
  if (typeof options === 'function') {
    callback = options;
    options = {};
  }

  if (hostname && (hostname.endsWith('harborline.social') || hostname.endsWith('digitaloceanspaces.com'))) {
    dns.resolve4(hostname, (err, addresses) => {
      if (err) {
        return originalLookup(hostname, options, callback);
      }
      if (options && options.all) {
        callback(null, addresses.map(addr => ({ address: addr, family: 4 })));
      } else {
        callback(null, addresses[0], 4);
      }
    });
  } else {
    originalLookup(hostname, options, callback);
  }
};
