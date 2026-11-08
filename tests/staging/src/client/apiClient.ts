export interface HttpResponse<T = any> {
  status: number;
  headers: Headers;
  data: T;
  rawText: string;
}

export class ApiClient {
  private readonly baseUrl: string;
  private token?: string;

  constructor(baseUrl: string, token?: string) {
    this.baseUrl = baseUrl.replace(/\/+$/, '');
    this.token = token;
  }

  setToken(token: string): void {
    this.token = token;
  }

  getToken(): string | undefined {
    return this.token;
  }

  async request<T = any>(
    path: string,
    options: {
      method?: string;
      headers?: Record<string, string>;
      body?: any;
    } = {}
  ): Promise<HttpResponse<T>> {
    const url = path.startsWith('http://') || path.startsWith('https://')
      ? path
      : `${this.baseUrl}${path.startsWith('/') ? path : `/${path}`}`;

    const headers: Record<string, string> = {
      Accept: 'application/json',
      ...options.headers,
    };

    if (this.token && !headers.Authorization) {
      headers.Authorization = `Bearer ${this.token}`;
    }

    let payload: string | undefined;
    if (options.body !== undefined) {
      if (typeof options.body === 'string') {
        payload = options.body;
      } else {
        headers['Content-Type'] = headers['Content-Type'] || 'application/json';
        payload = JSON.stringify(options.body);
      }
    }

    const response = await fetch(url, {
      method: options.method || 'GET',
      headers,
      body: payload,
    });

    const rawText = await response.text();
    let data: T;
    try {
      data = JSON.parse(rawText) as T;
    } catch {
      data = rawText as unknown as T;
    }

    return {
      status: response.status,
      headers: response.headers,
      data,
      rawText,
    };
  }

  get<T = any>(path: string, headers?: Record<string, string>): Promise<HttpResponse<T>> {
    return this.request<T>(path, { method: 'GET', headers });
  }

  post<T = any>(path: string, body?: any, headers?: Record<string, string>): Promise<HttpResponse<T>> {
    return this.request<T>(path, { method: 'POST', body, headers });
  }

  put<T = any>(path: string, body?: any, headers?: Record<string, string>): Promise<HttpResponse<T>> {
    return this.request<T>(path, { method: 'PUT', body, headers });
  }

  delete<T = any>(path: string, headers?: Record<string, string>): Promise<HttpResponse<T>> {
    return this.request<T>(path, { method: 'DELETE', headers });
  }
}
