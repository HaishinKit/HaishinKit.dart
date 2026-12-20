using System.IO.Compression;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

// Avoid reflection-based JSON serialization, which is unavailable under
// Native AOT. Handle mobile v1 snapshots and NuGet 0.2.0 single-scene ledgers.
internal static class Scenes
{
    private const int Limit = 32 * 1024 * 1024;
    // Allow room for base64 expansion in the internal Dart snapshot only.
    private const int SnapshotLimit = Limit * 3 / 2;

    [UnmanagedCallersOnly(EntryPoint = "hk_scene", CallConvs = [typeof(CallConvCdecl)])]
    internal static unsafe int ConvertScene(int read, byte* data, int length, byte** result)
    {
        if (data == null || result == null || length <= 0 ||
            length > (read == 1 ? Limit : SnapshotLimit)) return -1;
        try
        {
            var input = new ReadOnlySpan<byte>(data, length);
            var bytes = read == 1 ? Read(input) : Write(input);
            if (bytes.Length > (read == 1 ? SnapshotLimit : Limit)) return -1;
            var output = (byte*)NativeMemory.Alloc((nuint)bytes.Length);
            bytes.CopyTo(new Span<byte>(output, bytes.Length));
            *result = output;
            return bytes.Length;
        }
        catch (NotSupportedException) { return -2; }
        catch (Exception) { return -1; }
    }

    private const string Manifest = """{"format":"haishinkit.scene","version":"0.2.0"}""";

    private const string MobileManifest = """{"format":"haishinkit.scene","version":1}""";

    private static byte[] Read(ReadOnlySpan<byte> input)
    {
        const int maxJson = 4 * 1024 * 1024;
        if (!input.StartsWith("PK"u8))
        {
            if (input.Length > maxJson) throw new InvalidDataException();
            var standalone = JsonNode.Parse(input)!.AsObject();
            Validate(standalone);
            standalone["resources"] = new JsonObject();
            return Encoding.UTF8.GetBytes(standalone.ToJsonString());
        }
        using var archive = new ZipArchive(new MemoryStream(input.ToArray()));
        if (archive.Entries.Count > 259) throw new InvalidDataException();
        var entries = archive.Entries.ToDictionary(entry => entry.FullName);
        var mobile = true;
        if (entries.TryGetValue("manifest.json", out var header))
        {
            var manifest = JsonNode.Parse(Load(header, 65536));
            mobile = JsonNode.DeepEquals(manifest, JsonNode.Parse(MobileManifest));
            if (!mobile && !JsonNode.DeepEquals(manifest, JsonNode.Parse(Manifest)))
                throw new NotSupportedException();
        }
        var document = JsonNode.Parse(Load(entries["scene.json"], maxJson))!.AsObject();
        JsonObject root;
        JsonObject resources;
        if (mobile)
        {
            root = document;
            resources = new JsonObject();
            foreach (var (name, item) in entries)
            {
                if (name is "scene.json" or "manifest.json") continue;
                if (name == "media/" && item.Length == 0) continue;
                if (!name.StartsWith("media/", StringComparison.Ordinal)) throw new InvalidDataException();
                resources.Add(name[6..], name);
            }
        }
        else
        {
            if (document["selectedIndex"]!.GetValue<int>() != 0) throw new NotSupportedException();
            root = document["scenes"]!.AsArray().Single()!.AsObject();
            resources = root["resources"]?.AsObject() ?? new JsonObject();
        }
        // Keep the complete resource ledger, including unreferenced files.
        // Rights can refer to an asset independently of any visible node.
        Validate(root);
        var remaining = Limit;
        var media = new JsonObject();
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (key, entry) in resources)
        {
            CheckName(key);
            if (!names.Add(key.Normalize()) || names.Count > 256) throw new InvalidDataException();
            var path = entry!.GetValue<string>();
            var bytes = Load(entries[path], remaining);
            remaining -= bytes.Length;
            var extension = Path.GetExtension(path);
            if (!mobile && path != MediaPath(bytes, extension)) throw new InvalidDataException();
            media[key] = new JsonObject
            {
                ["extension"] = extension,
                ["bytes"] = Convert.ToBase64String(bytes)
            };
        }
        root["resources"] = media;
        return Encoding.UTF8.GetBytes(root.ToJsonString());
    }

    private static byte[] Load(ZipArchiveEntry entry, int limit)
    {
        if (entry.Length > limit) throw new InvalidDataException();
        using var stream = entry.Open();
        byte[] bytes = new byte[checked((int)entry.Length)];
        stream.ReadExactly(bytes);
        if (stream.ReadByte() != -1) throw new InvalidDataException();
        return bytes;
    }

    private static byte[] Write(ReadOnlySpan<byte> input)
    {
        var root = JsonNode.Parse(input)!.AsObject();
        using var output = new MemoryStream();
        using (var zip = new ZipArchive(output, ZipArchiveMode.Create, true))
        {
            void Add(string name, byte[] bytes)
            {
                using var stream = zip.CreateEntry(name).Open();
                stream.Write(bytes);
            }
            // Only the collection format can carry the rights ledger.
            var mobile = root["rights"] is null;
            Add("manifest.json", Encoding.UTF8.GetBytes(mobile ? MobileManifest : Manifest));
            var resources = new JsonObject();
            var remaining = Limit;
            Validate(root);
            var paths = new HashSet<string>();
            var contentPaths = new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            void Store(string key, string extension, byte[] bytes)
            {
                CheckName(key);
                if (extension.Length > 0) CheckName(extension);
                var path = mobile ? "media/" + key : MediaPath(bytes, extension);
                contentPaths.Add(key.Normalize(), MediaPath(bytes, extension));
                remaining -= bytes.Length;
                if (remaining < 0) throw new InvalidDataException();
                if (paths.Add(path)) Add(path, bytes);
                resources.Add(key, path);
                if (resources.Count > 256) throw new InvalidDataException();
            }
            if (root["resources"] is JsonObject original)
            {
                foreach (var (key, item) in original)
                    Store(key, item!["extension"]!.GetValue<string>(),
                        Convert.FromBase64String(item["bytes"]!.GetValue<string>()));
            }
            foreach (var (asset, fields) in Media(root))
            {
                var source = fields["source"]!.GetValue<string>();
                if (source.StartsWith("media/", StringComparison.Ordinal))
                {
                    if (!resources.ContainsKey(source[6..])) throw new InvalidDataException();
                    continue;
                }

                var extension = source.Split(',', 2)[0] switch
                {
                    "data:video/mp4;base64" when asset => "mp4",
                    "data:video/x-m4v;base64" when asset => "m4v",
                    "data:video/mp2t;base64" when asset => "ts",
                    "data:image/jpeg;base64" when !asset => "jpg",
                    "data:image/png;base64" when !asset => "png",
                    _ => throw new NotSupportedException()
                };
                var bytes = Convert.FromBase64String(source[(source.IndexOf(',') + 1)..]);
                var path = MediaPath(bytes, "." + extension);
                var key = path[6..];
                if (!resources.ContainsKey(key)) Store(key, "." + extension, bytes);
                else if (contentPaths[key] != path) throw new InvalidDataException();
                fields["source"] = path;
            }
            JsonObject document;
            if (mobile)
            {
                root.Remove("resources");
                root.Remove("rights");
                document = root;
            }
            else
            {
                root["resources"] = resources;
                document = new JsonObject { ["selectedIndex"] = 0, ["scenes"] = new JsonArray(root) };
            }
            var snapshot = Encoding.UTF8.GetBytes(document.ToJsonString());
            if (snapshot.Length > 4 * 1024 * 1024) throw new InvalidDataException();
            Add("scene.json", snapshot);
        }
        return output.ToArray();
    }

    private static string MediaPath(byte[] data, string extension) =>
        $"media/{Convert.ToHexStringLower(SHA256.HashData(data))}{extension}";

    private static void CheckName(string name)
    {
        if (name is "" or "." or ".." || name.Length > 255 ||
            name.Any(c => c is '/' or '\\' or ':' || char.IsControl(c)))
            throw new InvalidDataException();
    }

    private static void Validate(JsonObject root)
    {
        if (root["type"]!.GetValue<string>() is not ("screen" or "container"))
            throw new InvalidDataException();
        if (root["rights"] is { } rights)
        {
            var ledger = rights.AsObject();
            if (ledger["assets"] is { } assets)
                foreach (var asset in assets.AsArray()) _ = asset!.AsObject();
            if (ledger["scene"] is { } scene) _ = scene.AsObject();
        }
        var ids = new HashSet<string>();
        void Visit(JsonObject node, int depth)
        {
            if (depth > 16 || ids.Count >= 256 || !ids.Add(node["id"]!.GetValue<string>()))
                throw new InvalidDataException();
            if (node["type"]!.GetValue<string>() is "image" or "asset" &&
                string.IsNullOrWhiteSpace(node["elements"]?["source"]?.GetValue<string>()))
                throw new InvalidDataException();
            foreach (var child in node["children"]!.AsArray()) Visit(child!.AsObject(), depth + 1);
        }
        Visit(root, 0);
    }

    private static IEnumerable<(bool Asset, JsonObject Fields)> Media(JsonObject root)
    {
        foreach (var child in root["children"]!.AsArray())
        {
            var type = child!["type"]!.GetValue<string>();
            if (type is "image" or "asset") yield return (type == "asset", child["elements"]!.AsObject());
            foreach (var nested in Media(child.AsObject())) yield return nested;
        }
    }
}
