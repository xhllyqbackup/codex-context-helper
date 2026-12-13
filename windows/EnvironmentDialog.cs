using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;
using CodexContextV2;

class EnvironmentDialog:Form {
 readonly Func<List<EnvironmentCheck>> scan;readonly Action reload;
 readonly DataGridView table=new DataGridView();readonly Label summary=new Label();
 readonly Button check=new Button();int generation;
 public EnvironmentDialog(Func<List<EnvironmentCheck>> scanner,Action reloadConfiguration){
  scan=scanner;reload=reloadConfiguration;Text=L.T("环境检测 · 缺项不会阻止窗口打开");Font=new Font("Microsoft YaHei UI",10);ClientSize=new Size(1120,570);MinimumSize=new Size(800,430);StartPosition=FormStartPosition.CenterParent;
  var layout=new TableLayoutPanel{Dock=DockStyle.Fill,Padding=new Padding(16),ColumnCount=1,RowCount=4};layout.RowStyles.Add(new RowStyle(SizeType.Absolute,44));layout.RowStyles.Add(new RowStyle(SizeType.Percent,100));layout.RowStyles.Add(new RowStyle(SizeType.Absolute,42));layout.RowStyles.Add(new RowStyle(SizeType.Absolute,48));Controls.Add(layout);
  summary.Text=L.T("正在检测，请稍候…");summary.Dock=DockStyle.Fill;summary.ForeColor=Color.FromArgb(40,95,145);layout.Controls.Add(summary,0,0);
  table.Dock=DockStyle.Fill;table.ReadOnly=true;table.AllowUserToAddRows=false;table.AllowUserToDeleteRows=false;table.RowHeadersVisible=false;table.BackgroundColor=Color.White;table.AutoSizeColumnsMode=DataGridViewAutoSizeColumnsMode.Fill;table.AutoSizeRowsMode=DataGridViewAutoSizeRowsMode.AllCells;table.DefaultCellStyle.WrapMode=DataGridViewTriState.True;table.DefaultCellStyle.Padding=new Padding(5);table.Columns.Add(new DataGridViewTextBoxColumn{Name="name",HeaderText=L.T("检查项目"),FillWeight=70});table.Columns.Add(new DataGridViewTextBoxColumn{Name="status",HeaderText=L.T("结果"),FillWeight=45});table.Columns.Add(new DataGridViewTextBoxColumn{Name="detail",HeaderText=L.T("检测说明"),FillWeight=170});table.Columns.Add(new DataGridViewTextBoxColumn{Name="action",HeaderText=L.T("怎么处理"),FillWeight=160});layout.Controls.Add(table,0,1);
  layout.Controls.Add(new Label{Text=L.T("仅检查本地资料与路径属性，不读取账号认证或聊天。未验证的写入权限将在保存时核验。"),Dock=DockStyle.Fill,ForeColor=Color.DimGray},0,2);
  var buttons=new FlowLayoutPanel{Dock=DockStyle.Fill};check.Text=L.T("重新检测");check.Width=130;check.Height=38;check.Click+=delegate{RunScan();};buttons.Controls.Add(check);var apply=new Button{Text=L.T("修复后重新读取配置"),Width=210,Height=38};apply.Click+=delegate{reload();RunScan();};buttons.Controls.Add(apply);var close=new Button{Text=L.T("关闭检测"),Width=130,Height=38};close.Click+=delegate{Close();};buttons.Controls.Add(close);layout.Controls.Add(buttons,0,3);Shown+=delegate{RunScan();};
 }
 void RunScan(){int request=++generation;check.Enabled=false;summary.Text=L.T("正在重新检测，主窗口仍可使用…");Task.Factory.StartNew(delegate{try{return scan();}catch(Exception e){return new List<EnvironmentCheck>{new EnvironmentCheck{Name="检测过程",Status="需处理",Detail=e.Message,Action=L.T("检查所选路径后再次检测；不影响窗口打开。")}};}}).ContinueWith(t=>{if(IsDisposed||Disposing)return;try{BeginInvoke(new Action(delegate{if(request!=generation)return;table.Rows.Clear();foreach(var item in t.Result){int row=table.Rows.Add(L.Detail(item.Name),L.Detail(item.Status),L.Detail(item.Detail),L.Detail(item.Action));table.Rows[row].Cells["status"].Style.ForeColor=item.Status=="正常"?Color.FromArgb(20,115,75):item.Status=="需处理"?Color.FromArgb(170,90,10):Color.DimGray;}int missing=t.Result.Count(x=>x.Status=="需处理");summary.Text=missing==0?L.T("未发现明确缺项。写入权限和账号使用能力仍按实际操作核验。"):L.T("发现 ")+missing+L.T(" 项需处理；可以继续查看窗口，修复后重新读取即可。");check.Enabled=true;}));}catch(InvalidOperationException){};});}
}
