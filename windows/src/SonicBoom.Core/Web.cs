// Plain HTTPS requests: ElevenLabs' voice names, GitHub's list of releases, and an update's download.

using System.Net;
using System.Net.Http;

namespace SonicBoom;

/// <summary>A request that got no answer, with a short reason.</summary>
public sealed class WebFailure(string message) : Exception(message);

public static class Web
{
    private static readonly HttpClient Client = new(new HttpClientHandler { UseCookies = false }) { Timeout = Timeout.InfiniteTimeSpan };

    /// <summary>The status and body; refuses a body over `limit` bytes, and gives up after `wait`.</summary>
    public static async Task<(int Status, byte[] Data)> SendAsync(HttpRequestMessage request, long limit, TimeSpan wait)
    {
        using var patience = new CancellationTokenSource(wait);
        try
        {
            using var response = await Client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, patience.Token).ConfigureAwait(false);
            using var body = await response.Content.ReadAsStreamAsync().ConfigureAwait(false);
            // A stalled read is ended by closing it: older .NET can't cancel it.
            using var closing = patience.Token.Register(body.Dispose);
            using var data = new MemoryStream();
            var buffer = new byte[64 * 1024];
            while (await body.ReadAsync(buffer, 0, buffer.Length, patience.Token).ConfigureAwait(false) is var count and > 0)
            {
                data.Write(buffer, 0, count);
                if (data.Length > limit) throw new WebFailure("the answer is too large");
            }
            return ((int)response.StatusCode, data.ToArray());
        }
        catch (Exception) when (patience.IsCancellationRequested) { throw new WebFailure("it took too long"); }
        catch (HttpRequestException error) { throw new WebFailure((error.InnerException as WebException)?.Status.ToString() ?? "no connection"); }
        catch (Exception error) when (error is IOException or ObjectDisposedException) { throw new WebFailure("the connection was lost"); }
    }
}
