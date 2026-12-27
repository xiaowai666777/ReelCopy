using System.IO;
using System.Text.Json;
using ReelCopy.Core;

namespace ReelCopy.Desktop;

public partial class MainWindow
{
    // Do not carry card paths, destinations, or project names into the next shoot.
    private sealed record Preferences(int Gap, bool List, Layout Structure, bool ByExtension,
        bool Dated, bool VerifyTwice, bool SkipDuplicates);

    private string PreferencesPath => Path.Combine(state,"preferences.json");
    private void LoadPreferences()
    {
        try
        {
            if (!File.Exists(PreferencesPath)) return;
            var prefs=JsonSerializer.Deserialize<Preferences>(File.ReadAllBytes(PreferencesPath));
            if (prefs==null || prefs.Gap is not (30 or 120 or 1440) || !Enum.IsDefined(prefs.Structure)) return;
            gap=prefs.Gap;
            if (gap==30) ShortGap.IsChecked=true;
            if (gap==1440) DayGap.IsChecked=true;
            if (prefs.List) ListMode.IsChecked=true;
            if (prefs.Structure==Layout.Original) ByOriginal.IsChecked=true;
            if (prefs.Structure==Layout.Flat) ByFlat.IsChecked=true;
            SplitFormat.IsChecked=prefs.ByExtension;
            PrefixDate.IsChecked=prefs.Dated;
            Strict.IsChecked=prefs.VerifyTwice;
            Dedup.IsChecked=prefs.SkipDuplicates;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        { System.Diagnostics.Debug.WriteLine(e.Message); }
    }

    private void SavePreferences()
    {
        try
        {
            var options=ReadOptions();
            var prefs=new Preferences(gap,ListMode.IsChecked==true,options.Layout,options.SplitFormat,
                options.PrefixDate,options.Strict,options.Dedup);
            Directory.CreateDirectory(state);
            string pending=PreferencesPath+"."+Guid.NewGuid().ToString("N");
            using (var file=File.Open(pending,FileMode.CreateNew,FileAccess.Write))
                JsonSerializer.Serialize(file,prefs);
            File.Move(pending,PreferencesPath,true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        { System.Diagnostics.Debug.WriteLine(e.Message); }
    }
}
