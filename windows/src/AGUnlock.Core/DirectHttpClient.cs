using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Text;

namespace AGUnlock.Core;

public interface IDirectHttpClient
{
    Task<DirectHttpResponse> SendAsync(
        string url,
        string? localSourceIp = null,
        (string Host, string Ip)? resolve = null,
        bool postJsonEmpty = false,
        bool isDoh = false,
        byte[]? postBody = null,
        CancellationToken ct = default);
}

public sealed class DirectHttpClient : IDirectHttpClient
{
    private const int MaxResponseBytes = 1048576;
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(7);

    public async Task<DirectHttpResponse> SendAsync(
        string url,
        string? localSourceIp = null,
        (string Host, string Ip)? resolve = null,
        bool postJsonEmpty = false,
        bool isDoh = false,
        byte[]? postBody = null,
        CancellationToken ct = default)
    {
        string peerIp = string.Empty;
        IPAddress? bindIp = null;
        if (!string.IsNullOrWhiteSpace(localSourceIp) && IPAddress.TryParse(localSourceIp, out var parsedBind))
        {
            bindIp = parsedBind;
        }

        using var handler = new SocketsHttpHandler
        {
            UseProxy = false,
            AllowAutoRedirect = false,
            ConnectTimeout = ConnectTimeout,
            ConnectCallback = async (context, token) =>
            {
                IPAddress[] targets;
                if (resolve is var (targetHost, targetIpStr) &&
                    string.Equals(context.DnsEndPoint.Host, targetHost, StringComparison.OrdinalIgnoreCase) &&
                    IPAddress.TryParse(targetIpStr, out var pinnedIp))
                {
                    targets = [pinnedIp];
                }
                else
                {
                    var all = await Dns.GetHostAddressesAsync(context.DnsEndPoint.Host, AddressFamily.InterNetwork, token).ConfigureAwait(false);
                    if (all.Length == 0)
                    {
                        throw new EngineException($"Не удалось разрешить {context.DnsEndPoint.Host}");
                    }
                    targets = all;
                }

                Exception? lastError = null;
                foreach (var targetIp in targets)
                {
                    var socket = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)
                    {
                        NoDelay = true
                    };
                    try
                    {
                        if (bindIp != null)
                        {
                            socket.Bind(new IPEndPoint(bindIp, 0));
                        }
                        using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(token);
                        connectCts.CancelAfter(ConnectTimeout);
                        await socket.ConnectAsync(new IPEndPoint(targetIp, context.DnsEndPoint.Port), connectCts.Token).ConfigureAwait(false);
                        if (socket.RemoteEndPoint is IPEndPoint remoteEp)
                        {
                            peerIp = remoteEp.Address.ToString();
                        }
                        return new NetworkStream(socket, ownsSocket: true);
                    }
                    catch (Exception ex)
                    {
                        socket.Dispose();
                        lastError = ex;
                    }
                }

                throw new EngineException($"Ошибка подключения к {context.DnsEndPoint.Host}: {lastError?.Message ?? "таймаут"}", lastError!);
            }
        };

        using var client = new HttpClient(handler, disposeHandler: true)
        {
            Timeout = RequestTimeout
        };

        bool isPost = postJsonEmpty || postBody != null;
        using var request = new HttpRequestMessage(isPost ? HttpMethod.Post : HttpMethod.Get, url);
        if (isDoh)
        {
            request.Version = HttpVersion.Version20;
            request.VersionPolicy = HttpVersionPolicy.RequestVersionOrLower;
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/dns-message"));
        }
        if (postBody != null)
        {
            request.Content = new ByteArrayContent(postBody);
            request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        }
        else if (postJsonEmpty)
        {
            request.Content = new StringContent("{}", Encoding.UTF8, "application/json");
        }

        var sw = Stopwatch.StartNew();
        try
        {
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            var body = await ReadBoundedAsync(response.Content, ct).ConfigureAwait(false);
            sw.Stop();
            var contentType = response.Content.Headers.ContentType?.MediaType ?? string.Empty;
            return new DirectHttpResponse((int)response.StatusCode, peerIp, sw.Elapsed.TotalSeconds, contentType, body);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw new EngineCancelledException();
        }
        catch (OperationCanceledException ex)
        {
            throw new EngineException("Тайм-аут HTTP-запроса (exit 28)", ex);
        }
        catch (HttpRequestException ex) when (ex.InnerException is System.Security.Authentication.AuthenticationException)
        {
            throw new EngineException($"Ошибка TLS-сертификата (exit 60): {ex.InnerException.Message}", ex);
        }
        catch (HttpRequestException ex)
        {
            throw new EngineException($"Ошибка сети: {ex.Message}", ex);
        }
    }

    private static async Task<byte[]> ReadBoundedAsync(HttpContent content, CancellationToken ct)
    {
        if (content.Headers.ContentLength is long len && len > MaxResponseBytes)
        {
            throw new EngineException("Ответ превышает допустимый размер 1 МБ");
        }

        await using var stream = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var ms = new MemoryStream();
        var buffer = new byte[16384];
        while (true)
        {
            int read = await stream.ReadAsync(buffer, ct).ConfigureAwait(false);
            if (read == 0)
            {
                break;
            }
            if (ms.Length + read > MaxResponseBytes)
            {
                throw new EngineException("Ответ превышает допустимый размер 1 МБ");
            }
            ms.Write(buffer, 0, read);
        }
        return ms.ToArray();
    }
}
