using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.Web.Script.Serialization;

namespace CodexContextV2 {
public class ModelChoice {
 public string Id, Name, Source, Visibility;
 public long? DefaultWindow, DefaultCompact, DefaultDeclaredCompact, MaxWindow, CustomWindow, CustomCompact;
 public long? LoadedWindow, LoadedCompact;
 public int EffectivePercent=100;
 public bool CatalogSupported, Checked, Linked=true;
 public decimal Ratio=80;
 public long? Window {get{return CustomWindow??DefaultWindow;}}
 public long? Compact {get{long? cap=Window.HasValue?(long?)(Window.Value*9/10):null;long? value=CustomCompact??DefaultDeclaredCompact;return value.HasValue&&cap.HasValue?Math.Min(value.Value,cap.Value):value??cap;}}
 public bool Modified {get{return CustomWindow.HasValue||CustomCompact.HasValue;}}
 public bool Dirty {get{return CustomWindow!=LoadedWindow||CustomCompact!=LoadedCompact;}}
}
public class ModelManager {
 public List<ModelChoice> Models=new List<ModelChoice>();
 public string ConfigPath,Home,ActiveModel,SourceDescription,OriginalCatalog;
 public string ManagedPath,BasePath,StatePath; public bool Managed;
 public byte[] RootBytes; public string RootText;
 Dictionary<string,object> baseline; Dictionary<string,byte[]> snapshots=new Dictionary<string,byte[]>(StringComparer.OrdinalIgnoreCase);
 static JavaScriptSerializer Json(){return new JavaScriptSerializer{MaxJsonLength=16000000,RecursionLimit=100};}
 public static string Quote(string s){return Json().Serialize(s);}
 public static Dictionary<string,object> Parse(string s){return Json().Deserialize<Dictionary<string,object>>(s);}
 static string Str(Dictionary<string,object> d,string key){object v;return d.TryGetValue(key,out v)&&v!=null?Convert.ToString(v,CultureInfo.InvariantCulture):null;}
 static long? Num(Dictionary<string,object> d,string key){long n;return long.TryParse(Str(d,key),NumberStyles.Integer,CultureInfo.InvariantCulture,out n)?(long?)n:null;}
 static List<Dictionary<string,object>> Entries(Dictionary<string,object> d){object a;if(!d.TryGetValue("models",out a)||!(a is IEnumerable))throw new Exception("模型目录缺少官方 models 数组。");var list=new List<Dictionary<string,object>>();foreach(object x in (IEnumerable)a){var e=x as Dictionary<string,object>;if(e==null)throw new Exception("模型目录条目格式错误。");list.Add(e);}if(list.Count==0)throw new Exception("官方模型目录不能是空数组。");return list;}
 public static long DefaultThreshold(long context){return context*9/10;}
 public static string Format(long? n){return n.HasValue?n.Value.ToString("N0",CultureInfo.InvariantCulture)+" token  /  "+(n.Value/1000m).ToString("0.###",CultureInfo.InvariantCulture)+"K":"未知";}
 public static long ParseTokens(string text,bool kilos){decimal v;if(!decimal.TryParse(text.Replace(",","").Trim(),NumberStyles.Number,CultureInfo.InvariantCulture,out v))throw new Exception("请输入数值；1K = 1,000 token。");if(kilos)v*=1000; if(v<1||v>2000000000||decimal.Truncate(v)!=v)throw new Exception("转换后须为正整数 token（最大 2,000,000,000）。");return (long)v;}
 public static string Input(long? n,bool kilos){return n.HasValue?(kilos?n.Value/1000m:n.Value).ToString("0.###",CultureInfo.InvariantCulture):"";}
 public void Load(string configPath,string cacheOverride) {
  defaultsRefreshed=false;
  ConfigPath=Path.GetFullPath(configPath);Home=Path.GetDirectoryName(ConfigPath);RootBytes=File.ReadAllBytes(ConfigPath);RootText=ConfigEngine.Decode(RootBytes);
  ActiveModel=ConfigEngine.ReadRoot(RootText,"model")??"";
  string managedDir=Path.Combine(Home,"context-helper");ManagedPath=Path.Combine(managedDir,"models.json");BasePath=Path.Combine(managedDir,"defaults.json");StatePath=Path.Combine(managedDir,"state.json");
  string catalog=ConfigEngine.ReadRoot(RootText,"model_catalog_json"); if(catalog!=null&&!Path.IsPathRooted(catalog))catalog=Path.GetFullPath(Path.Combine(Home,catalog));
  Managed=catalog!=null&&string.Equals(Path.GetFullPath(catalog),ManagedPath,StringComparison.OrdinalIgnoreCase);
  OriginalCatalog=catalog;
  Dictionary<string,object> current=null,uiPrefs=null;
  snapshots.Clear();Models.Clear();
  if(Managed){
   if(!File.Exists(BasePath)||!File.Exists(StatePath))throw new Exception("助手目录的默认值或状态文件缺失。请从备份恢复，避免猜测默认值。");
   baseline=Parse(File.ReadAllText(BasePath));current=Parse(File.ReadAllText(ManagedPath));
   var state=Parse(File.ReadAllText(StatePath));OriginalCatalog=Str(state,"original_catalog");SourceDescription=Str(state,"source")??"保存的模型默认目录";object prefs;if(state.TryGetValue("ui",out prefs))uiPrefs=prefs as Dictionary<string,object>;
  }else{
   string source=catalog;
   if(string.IsNullOrEmpty(source))source=cacheOverride??Path.Combine(Home,"models_cache.json");
   if(!File.Exists(source))throw new Exception("未找到模型目录。可先在 Codex 登录并刷新模型，或导入官方模型目录 JSON。");
   var doc=Parse(File.ReadAllText(source));baseline=new Dictionary<string,object>();baseline["models"]=Entries(doc);
   SourceDescription=source+"  "+(Str(doc,"fetched_at")??File.GetLastWriteTime(source).ToString("yyyy-MM-dd HH:mm"));current=baseline;
  }
  var originals=Entries(baseline).ToDictionary(x=>Str(x,"slug"),StringComparer.OrdinalIgnoreCase);
  foreach(var raw in Entries(current)){
   string id=Str(raw,"slug");if(string.IsNullOrWhiteSpace(id))throw new Exception("模型目录缺少 slug。");
   Dictionary<string,object> b;if(!originals.TryGetValue(id,out b))b=raw;
   long? ctx=Num(b,"context_window")??Num(b,"max_context_window");long? aut=Num(b,"auto_compact_token_limit");if(ctx.HasValue)aut=aut.HasValue?Math.Min(aut.Value,DefaultThreshold(ctx.Value)):DefaultThreshold(ctx.Value);
   var m=new ModelChoice{Id=id,Name=Str(b,"display_name")??id,DefaultWindow=ctx,DefaultCompact=aut,DefaultDeclaredCompact=Num(b,"auto_compact_token_limit"),MaxWindow=Num(b,"max_context_window"),EffectivePercent=(int)(Num(b,"effective_context_window_percent")??100),Source=SourceDescription,Visibility=Str(b,"visibility")??"list",CatalogSupported=true};
   if(Managed){long? w=Num(raw,"context_window");if(w!=Num(b,"context_window"))m.CustomWindow=w;long? c=Num(raw,"auto_compact_token_limit");if(c!=Num(b,"auto_compact_token_limit"))m.CustomCompact=c;}
   Models.Add(m);
  }
  if(!Models.Any(x=>x.Id==ActiveModel)&&ActiveModel!="")AddManual(ActiveModel);
  var active=Models.FirstOrDefault(x=>x.Id==ActiveModel);
  if(active!=null){long n;string w=ConfigEngine.ReadRoot(RootText,"model_context_window"),c=ConfigEngine.ReadRoot(RootText,"model_auto_compact_token_limit");if(w!=null&&long.TryParse(w.Replace("_",""),out n))active.CustomWindow=n;if(c!=null&&long.TryParse(c.Replace("_",""),out n))active.CustomCompact=n;}
  foreach(var m in Models){m.LoadedWindow=m.CustomWindow;m.LoadedCompact=m.CustomCompact;if(uiPrefs!=null){object p;if(uiPrefs.TryGetValue(m.Id,out p)){var d=p as Dictionary<string,object>;if(d!=null){object l;if(d.TryGetValue("linked",out l)&&l is bool)m.Linked=(bool)l;decimal r;string rs=Str(d,"ratio");if(decimal.TryParse(rs,NumberStyles.Number,CultureInfo.InvariantCulture,out r)&&r>=1&&r<=90)m.Ratio=r;}}}}
  foreach(string p in new[]{ManagedPath,BasePath,StatePath})snapshots[p]=File.Exists(p)?File.ReadAllBytes(p):null;
 }
 public ModelChoice AddManual(string id){if(!System.Text.RegularExpressions.Regex.IsMatch(id,@"^[A-Za-z0-9][A-Za-z0-9._:/-]{0,180}$"))throw new Exception("模型标识仅允许字母、数字、点、下划线、斜杠、冒号和短横线。");var exists=Models.FirstOrDefault(x=>x.Id==id);if(exists!=null)return exists;var m=new ModelChoice{Id=id,Name=id,Source="手动标识；默认容量未知，仅支持设为当前默认模型",Visibility="manual",CatalogSupported=false};Models.Add(m);return m;}
 bool defaultsRefreshed;
 public void RefreshDefaults(string path){
  var doc=Parse(File.ReadAllText(path));var next=new Dictionary<string,object>{{"models",Entries(doc)}};
  var entries=Entries(next);var unique=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
  foreach(var raw in entries){string id=Str(raw,"slug");if(string.IsNullOrWhiteSpace(id)||!unique.Add(id))throw new Exception("默认目录包含空模型标识或重复项。");}
  SourceDescription=path+"  "+(Str(doc,"fetched_at")??File.GetLastWriteTime(path).ToString("yyyy-MM-dd HH:mm"));
  foreach(var raw in entries){string id=Str(raw,"slug");var m=Models.FirstOrDefault(x=>x.Id==id);if(m==null){m=new ModelChoice{Id=id,CatalogSupported=true};Models.Add(m);}m.CatalogSupported=true;m.Name=Str(raw,"display_name")??id;m.DefaultWindow=Num(raw,"context_window")??Num(raw,"max_context_window");m.DefaultDeclaredCompact=Num(raw,"auto_compact_token_limit");m.DefaultCompact=m.DefaultWindow.HasValue?(long?)(m.DefaultDeclaredCompact.HasValue?Math.Min(m.DefaultDeclaredCompact.Value,DefaultThreshold(m.DefaultWindow.Value)):DefaultThreshold(m.DefaultWindow.Value)):m.DefaultDeclaredCompact;m.MaxWindow=Num(raw,"max_context_window");m.EffectivePercent=(int)(Num(raw,"effective_context_window_percent")??100);m.Visibility=Str(raw,"visibility")??"list";m.Source=SourceDescription;}
  foreach(var m in Models.Where(x=>x.CatalogSupported&&!unique.Contains(x.Id)).ToList()){m.CatalogSupported=false;m.Visibility="manual";m.Source="已从新目录移除；仅支持手动切换";}
  baseline=next;defaultsRefreshed=true;
 }
 public void Validate(ModelChoice m){
  if(m.CustomWindow.HasValue&&(m.CustomWindow.Value<=0||m.CustomWindow.Value>2000000000))throw new Exception(m.Id+"：容量必须是正整数。");
  if(m.MaxWindow.HasValue&&m.CustomWindow.HasValue&&m.CustomWindow.Value>m.MaxWindow.Value)throw new Exception(m.Id+"：容量超过模型最大支持上下文 "+Format(m.MaxWindow)+"。请调整或恢复默认。");
  if(m.CustomCompact.HasValue&&m.CustomCompact.Value<=0)throw new Exception(m.Id+"：压缩阈值必须为正整数。");
  if(m.Window.HasValue&&m.CustomCompact.HasValue&&m.CustomCompact.Value>DefaultThreshold(m.Window.Value))throw new Exception(m.Id+"：本版 Codex 会将阈值限制到容量的 90%，请填写不超过 "+Format(DefaultThreshold(m.Window.Value))+" 的值。");
 }
 public IList<FileChange> Plan(bool switchModel,ModelChoice selected) {
  if(switchModel&&selected==null)throw new Exception("请选择一个要切换的模型。");
  foreach(var m in Models.Where(x=>x.CatalogSupported))Validate(m);if(switchModel)Validate(selected);
  var rootChanges=new Dictionary<string,string>();
  var changes=new List<FileChange>();
  var edited=Parse(Json().Serialize(baseline));
  foreach(var raw in Entries(edited)){var m=Models.First(x=>x.Id==Str(raw,"slug"));if(m.CustomWindow.HasValue)raw["context_window"]=m.CustomWindow.Value;if(m.CustomCompact.HasValue)raw["auto_compact_token_limit"]=m.CustomCompact.Value;}
  bool custom=Models.Any(x=>x.CatalogSupported&&x.Modified);
  if(custom){
   rootChanges["model_catalog_json"]=Quote(ManagedPath);
   rootChanges["model_context_window"]=null;rootChanges["model_auto_compact_token_limit"]=null;
   AddChange(changes,ManagedPath,ConfigEngine.Encode(Json().Serialize(edited),false));
   if(!Managed||defaultsRefreshed)AddChange(changes,BasePath,ConfigEngine.Encode(Json().Serialize(baseline),false));
   var prefs=new Dictionary<string,object>();foreach(var m in Models)prefs[m.Id]=new Dictionary<string,object>{{"linked",m.Linked},{"ratio",m.Ratio}};
   var state=new Dictionary<string,object>{{"version",2},{"original_catalog",OriginalCatalog},{"source",SourceDescription},{"ui",prefs}};AddChange(changes,StatePath,ConfigEngine.Encode(Json().Serialize(state),false));
  }else if(Managed){rootChanges["model_catalog_json"]=OriginalCatalog==null?null:Quote(OriginalCatalog);rootChanges["model_context_window"]=null;rootChanges["model_auto_compact_token_limit"]=null;
  }else{rootChanges["model_context_window"]=null;rootChanges["model_auto_compact_token_limit"]=null;}
  if(switchModel){rootChanges["model"]=Quote(selected.Id);if(!selected.CatalogSupported){rootChanges["model_context_window"]=selected.CustomWindow.HasValue?selected.CustomWindow.Value.ToString():null;rootChanges["model_auto_compact_token_limit"]=selected.CustomCompact.HasValue?selected.CustomCompact.Value.ToString():null;}}
  bool bom=RootBytes.Length>=3&&RootBytes[0]==239&&RootBytes[1]==187&&RootBytes[2]==191;
  changes.Add(new FileChange{Path=ConfigPath,Before=RootBytes,After=ConfigEngine.Encode(ConfigEngine.PatchRoot(RootText,rootChanges),bom)});
  return changes.Where(x=>!ConfigEngine.Same(x.Before,x.After)).ToList();
 }
 void AddChange(List<FileChange> changes,string p,byte[] after){byte[] before;snapshots.TryGetValue(p,out before);changes.Add(new FileChange{Path=p,Before=before,After=after});}
 public SaveResult Save(string backupRoot,bool switchModel,ModelChoice selected){var result=ConfigEngine.SaveBatch(Plan(switchModel,selected),backupRoot);foreach(var m in Models){m.LoadedWindow=m.CustomWindow;m.LoadedCompact=m.CustomCompact;}return result;}
}
}
