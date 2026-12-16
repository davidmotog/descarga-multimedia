using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

internal static class Actualizador
{
    const string Repo = "davidmotog/descarga-multimedia";
    const string Nombre = "DescargaMultimedia.exe";
    internal sealed class Publicacion
    {
        public string tag_name { get; set; }
        public bool prerelease { get; set; }
        public bool draft { get; set; }
        public Archivo[] assets { get; set; }
    }
    internal sealed class Archivo
    {
        public string name { get; set; }
        public string digest { get; set; }
    }

    static int[] Componentes(string version)
    {
        if (!Regex.IsMatch(version, @"\A[0-9]{1,4}\.[0-9]{4}\.[0-9]{1,2}\.[0-9]{1,2}(?:\.[0-9]{1,5})?\z"))
            throw new InvalidDataException("Versión de GitHub no válida.");
        var partes = version.Split('.').Select(Int32.Parse).ToArray();
        Array.Resize(ref partes, 5);
        return partes;
    }

    internal static bool Posterior(string nueva, string actual)
    {
        var a = Componentes(nueva);
        var b = Componentes(actual);
        for (int i = 0; i < a.Length; i++)
            if (a[i] != b[i]) return a[i] > b[i];
        return false;
    }

    internal static async Task<Publicacion> Consultar(HttpClient http)
    {
        var datos = await http.GetStringAsync("https://api.github.com/repos/" + Repo + "/releases/latest");
        var p = new JavaScriptSerializer().Deserialize<Publicacion>(datos);
        if (p == null || p.draft || p.prerelease || String.IsNullOrEmpty(p.tag_name) || p.tag_name[0] != 'v')
            throw new InvalidDataException("No se encontró una versión estable.");
        return Posterior(p.tag_name.Substring(1), Programa.Version) ? p : null;
    }

    internal static async Task<string> Preparar(HttpClient http, Publicacion p, string destino)
    {
        var exe = p.assets.Single(x => x.name == Nombre);
        if (!Regex.IsMatch(exe.digest ?? "", @"\Asha256:[a-f0-9]{64}\z"))
            throw new InvalidDataException("GitHub no indica un SHA-256 válido.");
        string url = "https://github.com/" + Repo + "/releases/download/" + p.tag_name + "/";
        string suma = (await http.GetStringAsync(url + "SHA256SUMS.txt")).Trim();
        if (!String.Equals(suma, exe.digest.Substring(7) + "  " + Nombre, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("El archivo de sumas no coincide con GitHub.");
        byte[] datos = await http.GetByteArrayAsync(url + Nombre);
        using (var sha = SHA256.Create())
            if (!String.Equals(BitConverter.ToString(sha.ComputeHash(datos)).Replace("-", ""),
                exe.digest.Substring(7), StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("El SHA-256 de la descarga no coincide.");
        string nuevo = destino + "." + Guid.NewGuid().ToString("N") + ".tmp";
        using (var salida = new FileStream(nuevo, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            salida.Write(datos, 0, datos.Length);
        try
        {
            var info = FileVersionInfo.GetVersionInfo(nuevo);
            if (info.ProductName != "Descarga Multimedia" || "v" + info.ProductVersion != p.tag_name)
                throw new InvalidDataException("Producto o versión incorrectos.");
            return nuevo;
        }
        catch { File.Delete(nuevo); throw; }
    }

    internal static void Instalar(string nuevo, string destino)
    {
        // File.Replace falla si el ejecutable está abierto. Renombrarlo conserva una copia recuperable.
        string copia = destino + "." + Programa.Version + "." + Guid.NewGuid().ToString("N").Substring(0, 8) + ".bak";
        File.Move(destino, copia);
        try
        {
            File.Move(nuevo, destino);
            try
            {
                using (var proceso = Process.Start(new ProcessStartInfo(destino) { UseShellExecute = false }))
                    if (proceso == null) throw new IOException("No se pudo iniciar la nueva versión.");
            }
            catch { File.Move(destino, nuevo); throw; }
        }
        catch
        {
            if (!File.Exists(destino)) File.Move(copia, destino);
            throw;
        }
    }
}
