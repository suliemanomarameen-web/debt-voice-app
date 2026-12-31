import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/accountant_service.dart';
import '../services/inventory_service.dart';

class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key});
  @override State<InventoryScreen> createState()=>_InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen>{
  List<Map<String,dynamic>> categories=[],products=[],sessions=[],items=[];
  Map<String,dynamic>? session;
  Map<String,dynamic> summary={};
  List<Map<String,dynamic>> extraDebts=[];
  bool loading=true;
  String search='',categoryFilter='الكل',sort='name';
  final searchCtrl=TextEditingController(),cashCtrl=TextEditingController(),toCtrl=TextEditingController(),fromCtrl=TextEditingController();
  Timer? financialTimer;
  double n(dynamic v)=>v is num?v.toDouble():0;
  String money(dynamic v)=>n(v).toStringAsFixed(2);
  String titleOf(Map<String,dynamic> s)=>s['name']?.toString().trim().isNotEmpty==true?s['name'].toString():'جرد '+s['started_at'].toString().substring(0,10)+' #'+s['id'].toString();
  String statusOf(String s)=>s=='draft'?'مسودة':s=='approved'?'معتمد':s=='corrected'?'مصحح':s;
  @override void initState(){super.initState();load();}
  @override void dispose(){financialTimer?.cancel();searchCtrl.dispose();cashCtrl.dispose();toCtrl.dispose();fromCtrl.dispose();super.dispose();}
  void snack(String s,[Color c=Colors.orange]){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s),backgroundColor:c));}

  Future<void> load({int? id})async{
    if(mounted)setState(()=>loading=true);
    try{
      categories=await InventoryService.getCategories();products=await InventoryService.getProducts();sessions=await InventoryService.getSessions();
      final wanted=id??(session==null?null:session!['id'] as int);
      Map<String,dynamic>? selected;
      if(wanted!=null)selected=await InventoryService.getSession(wanted);
      if(selected==null){for(final x in sessions){if(x['status']=='draft'){selected=x;break;}}}
      session=selected;
      if(selected!=null){
        final selectedId=selected['id'] as int;
        if(selected['status']=='draft') await InventoryService.ensureDraftItemsFromCatalogue(selectedId);
        items=await InventoryService.getItems(selectedId);
        summary=await InventoryService.getSummary(selectedId);
        extraDebts=await InventoryService.getExtraDebts(selectedId);
        cashCtrl.text=money(selected['cash_amount']);
        final totals=await InventoryService.getExtraDebtTotals(selectedId);
        toCtrl.text=money(totals['due_to_us']);fromCtrl.text=money(totals['due_from_us']);
      }else{items=[];summary={};extraDebts=[];cashCtrl.clear();toCtrl.clear();fromCtrl.clear();}
    }catch(e){snack('تعذر تحميل بيانات الجرد: '+e.toString(),Colors.red);}
    if(mounted)setState(()=>loading=false);
  }

  Future<String?> ask(String heading,String label,{String initial=''})async{
    final c=TextEditingController(text:initial);
    return showDialog<String>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,child:AlertDialog(
      title:Text(heading),content:TextField(controller:c,decoration:InputDecoration(labelText:label)),
      actions:[TextButton(onPressed:()=>Navigator.pop(x),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(x,c.text.trim()),child:const Text('حفظ'))])));
  }

  Future<void> newSession({int? copy,int? correction})async{
    final name=await ask(correction==null?'جرد جديد':'نسخة مصححة','اسم الجرد (اختياري)');
    if(name==null)return;
    try{
      final accountant=await AccountantService.getAccountantName()??'غير محدد';
      final id=await InventoryService.createSession(name:name,accountant:accountant,copyNamesUnitsFromSessionId:copy,correctionOfSessionId:correction);
      await load(id:id);snack('تم إنشاء مسودة الجرد',Colors.green);
    }catch(e){snack('تعذر إنشاء الجرد: '+e.toString(),Colors.red);}
  }

  void scheduleFinancialSave(){if(session==null||session!['status']!='draft')return;financialTimer?.cancel();financialTimer=Timer(const Duration(milliseconds:900),(){if(mounted)saveFinancials();});}

  Future<void> saveFinancials()async{
    financialTimer?.cancel();
    if(session==null||session!['status']!='draft')return;
    double value(TextEditingController c)=>double.tryParse(c.text.replaceAll(',','.'))??0;
    if(value(cashCtrl)<0||value(toCtrl)<0||value(fromCtrl)<0){snack('لا يمكن إدخال مبلغ سالب');return;}
    final id=session!['id'] as int;
    final totals=await InventoryService.getExtraDebtTotals(id);
    await InventoryService.saveFinancials(sessionId:id,cashAmount:value(cashCtrl),
      extraDueToUs:totals['due_to_us']??0,extraDueFromUs:totals['due_from_us']??0);
    await load(id:id);snack('تم حفظ المبالغ',Colors.green);
  }

  Future<void> approve()async{
    if(session==null)return;
    final missing=n(summary['uncounted_items']).toInt();
    final ok=await showDialog<bool>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,child:AlertDialog(
      title:const Text('اعتماد الجرد'),
      content:Text(missing>0?'يوجد '+missing.toString()+' صنف لم تُسجل كميته. سيُعتمد الجرد جزئياً وتبقى قيمتها غير محسوبة. هل تتابع؟':'سيتم تثبيت الجرد كنسخة نهائية. هل تتابع؟'),
      actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('مراجعة')),FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('اعتماد'))])));
    if(ok!=true)return;
    await saveFinancials();
    try{final id=session!['id'] as int;await InventoryService.approveSession(id);await load(id:id);snack('تم اعتماد الجرد',Colors.green);}catch(e){snack('تعذر الاعتماد: '+e.toString(),Colors.red);}
  }

  Future<void> deleteDraft()async{
    if(session==null)return;
    final ok=await showDialog<bool>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,child:AlertDialog(
      title:const Text('حذف المسودة؟'),content:const Text('سيتم حذف المسودة وبنودها فقط.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('حذف'))])));
    if(ok==true){await InventoryService.deleteDraft(session!['id'] as int);await load();}
  }

  Future<void> editExtraDebt([Map<String,dynamic>? debt])async{
    if(session==null||session!['status']!='draft')return;
    final person=TextEditingController(text:debt?['person_name']?.toString()??'');
    final dueTo=TextEditingController(text:money(debt?['due_to_us']));
    final dueFrom=TextEditingController(text:money(debt?['due_from_us']));
    final ok=await showDialog<bool>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,
      child:AlertDialog(title:Text(debt==null?'إضافة دين لشخص':'تعديل دين شخص'),
        content:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:person,decoration:const InputDecoration(labelText:'اسم الشخص')),
          TextField(controller:dueTo,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'له (للمحل)')),
          TextField(controller:dueFrom,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'عليه (على المحل)')),
        ]),
        actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('إلغاء')),
          FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('حفظ'))])));
    if(ok!=true)return;
    final to=dueTo.text.trim().isEmpty?0.0:(double.tryParse(dueTo.text.trim().replaceAll(',','.'))??-1.0);
    final from=dueFrom.text.trim().isEmpty?0.0:(double.tryParse(dueFrom.text.trim().replaceAll(',','.'))??-1.0);
    try{
      final id=session!['id'] as int;
      await InventoryService.saveExtraDebt(id:debt?['id'] as int?,sessionId:id,
        personName:person.text,dueToUs:to,dueFromUs:from);
      await saveFinancials();await load(id:id);
    }catch(e){snack('تعذر حفظ الدين: '+e.toString(),Colors.red);}
  }

  Future<void> removeExtraDebt(Map<String,dynamic> debt)async{
    if(session==null)return;
    final id=session!['id'] as int;
    await InventoryService.deleteExtraDebt(debt['id'] as int,id);
    await saveFinancials();await load(id:id);
  }

  Future<void> addCategory()async{final v=await ask('تصنيف جديد','اسم التصنيف');if(v!=null&&v.isNotEmpty){await InventoryService.saveCategory(v);await load();}}

  Future<void> editProduct([Map<String,dynamic>? p])async{
    final name=TextEditingController(text:p?['name']?.toString()??''),unit=TextEditingController(text:p?['unit']?.toString()??'');
    int? cat=p?['category_id'] as int?;
    final ok=await showDialog<bool>(context:context,builder:(x)=>StatefulBuilder(builder:(x,setD)=>Directionality(textDirection:TextDirection.rtl,child:AlertDialog(
      title:Text(p==null?'إضافة صنف':'تعديل صنف'),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:name,decoration:const InputDecoration(labelText:'اسم الصنف')),
        TextField(controller:unit,decoration:const InputDecoration(labelText:'وحدة القياس')),
        DropdownButtonFormField<int?>(value:cat,decoration:const InputDecoration(labelText:'التصنيف'),
          items:[const DropdownMenuItem<int?>(value:null,child:Text('غير مصنف')),...categories.map((c)=>DropdownMenuItem<int?>(value:c['id'] as int,child:Text(c['name'].toString())))],onChanged:(v)=>setD(()=>cat=v)),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('حفظ'))]))));
    if(ok!=true)return;
    try{
      final id=await InventoryService.saveProduct(id:p?['id'] as int?,name:name.text,unit:unit.text,categoryId:cat);
      await manageProductUnits(id);
      await load();
    }catch(e){snack(e.toString());}
  }

  Future<void> manageProductUnits(int productId) async {
    while(mounted){
      final units=await InventoryService.getProductUnits(productId);
      final action=await showDialog<String>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,
        child:AlertDialog(title:const Text('وحدات الصنف'),
          content:SizedBox(width:double.maxFinite,child:Column(mainAxisSize:MainAxisSize.min,children:[
            ...units.map((u)=>ListTile(dense:true,title:Text(u['unit_name'].toString()),
              subtitle:Text(u['is_base']==1?'الوحدة الأساسية': 'كل 1 '+u['unit_name'].toString()+' = '+u['conversion_factor'].toString()+' من الوحدة الأساسية'),
              trailing:u['is_base']==1?const Icon(Icons.star,color:Colors.amber):IconButton(icon:const Icon(Icons.delete_outline),onPressed:()=>Navigator.pop(x,'delete:'+u['id'].toString())))),
            if(units.isEmpty)const Text('لا توجد وحدات محفوظة'),
          ])),
          actions:[TextButton(onPressed:()=>Navigator.pop(x,'close'),child:const Text('إغلاق')),
            FilledButton.icon(onPressed:()=>Navigator.pop(x,'add'),icon:const Icon(Icons.add),label:const Text('إضافة وحدة'))])));
      if(action==null||action=='close')return;
      if(action.startsWith('delete:')){
        try{await InventoryService.deleteProductUnit(int.parse(action.substring(7)),productId);}catch(e){snack(e.toString());}
        continue;
      }
      if(action=='add'){
        final name=TextEditingController(),factor=TextEditingController(text:'1');
        final ok=await showDialog<bool>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,
          child:AlertDialog(title:const Text('إضافة وحدة قياس'),
            content:Column(mainAxisSize:MainAxisSize.min,children:[
              TextField(controller:name,decoration:const InputDecoration(labelText:'اسم الوحدة')),
              TextField(controller:factor,keyboardType:const TextInputType.numberWithOptions(decimal:true),
                decoration:const InputDecoration(labelText:'كمية الوحدة الأساسية في هذه الوحدة')),
            ]),
            actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('إلغاء')),
              FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('حفظ'))])));
        if(ok==true){
          final f=double.tryParse(factor.text.trim().replaceAll(',','.'))??0;
          try{await InventoryService.saveProductUnit(productId:productId,unitName:name.text,conversionFactor:f);}catch(e){snack(e.toString());}
        }
      }
    }
  }

  Future<void> addProductToSession()async{
    if(session==null)return;
    final name=TextEditingController(),unit=TextEditingController();
    final nameFocus=FocusNode(),unitFocus=FocusNode();
    final nameKey=GlobalKey(),unitKey=GlobalKey();
    int? cat;
    void reveal(GlobalKey key){
      WidgetsBinding.instance.addPostFrameCallback((_){
        final target=key.currentContext;
        if(target!=null)Scrollable.ensureVisible(target,alignment:0.12,duration:const Duration(milliseconds:220),curve:Curves.easeOut);
      });
    }
    nameFocus.addListener(() { if (nameFocus.hasFocus) reveal(nameKey); });
    unitFocus.addListener(() { if (unitFocus.hasFocus) reveal(unitKey); });
    final ok=await showDialog<bool>(context:context,builder:(x)=>StatefulBuilder(builder:(x,setD)=>Directionality(textDirection:TextDirection.rtl,child:Dialog(
      insetPadding:const EdgeInsets.symmetric(horizontal:16,vertical:18),
      child:Padding(padding:EdgeInsets.fromLTRB(16,14,16,MediaQuery.of(x).viewInsets.bottom+12),
        child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          const Text('إضافة صنف للجرد',style:TextStyle(fontSize:17,fontWeight:FontWeight.bold)),
          const SizedBox(height:10),
          Container(key:nameKey,child:TextField(focusNode:nameFocus,controller:name,decoration:const InputDecoration(labelText:'اسم الصنف',isDense:true,border:OutlineInputBorder()))),
          const SizedBox(height:8),
          Container(key:unitKey,child:TextField(focusNode:unitFocus,controller:unit,decoration:const InputDecoration(labelText:'وحدة القياس',isDense:true,border:OutlineInputBorder()))),
          const SizedBox(height:8),
          DropdownButtonFormField<int?>(value:cat,decoration:const InputDecoration(labelText:'التصنيف',isDense:true,border:OutlineInputBorder()),
            items:[const DropdownMenuItem<int?>(value:null,child:Text('غير مصنف')),...categories.map((c)=>DropdownMenuItem<int?>(value:c['id'] as int,child:Text(c['name'].toString())))],onChanged:(v)=>setD(()=>cat=v)),
          const SizedBox(height:12),
          Row(children:[Expanded(child:TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('إلغاء'))),const SizedBox(width:8),Expanded(child:FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('إضافة')))]),
        ])))))));
    nameFocus.dispose();unitFocus.dispose();
    if(ok!=true){name.dispose();unit.dispose();return;}
    try{final id=session!['id'] as int;await InventoryService.addProductToSession(sessionId:id,name:name.text,unit:unit.text,categoryId:cat);await load(id:id);}catch(e){snack(e.toString());}
    name.dispose();unit.dispose();
  }

  List<Map<String,dynamic>> get visibleItems{
    final q=search.trim().toLowerCase();
    var r=items.where((i)=>i['product_name'].toString().toLowerCase().contains(q)&&(categoryFilter=='الكل'||i['category_name']==categoryFilter)).toList();
    if(sort=='category'){r.sort((a,b)=>a['category_name'].toString().compareTo(b['category_name'].toString()));}
    else if(sort=='value_desc'){r.sort((a,b)=>n(b['total_value']).compareTo(n(a['total_value'])));}else if(sort=='value_asc'){r.sort((a,b)=>n(a['total_value']).compareTo(n(b['total_value'])));}
    else{r.sort((a,b)=>a['product_name'].toString().compareTo(b['product_name'].toString()));}
    return r;
  }

  @override Widget build(BuildContext context)=>DefaultTabController(length:3,child:Directionality(textDirection:TextDirection.rtl,child:Scaffold(
    appBar:AppBar(title:const Text('جرد البضاعة'),actions:[IconButton(onPressed:load,icon:const Icon(Icons.refresh))],
      bottom:const TabBar(tabs:[Tab(text:'الجرد الحالي'),Tab(text:'دليل الأصناف'),Tab(text:'سجل الجرد')])),
    body:loading?const Center(child:CircularProgressIndicator()):TabBarView(children:[currentTab(),productsTab(),historyTab()]))));

  Widget metric(String label,String value)=>SizedBox(width:110,child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text(label,style:const TextStyle(color:Colors.grey,fontSize:10)),Text(value,style:const TextStyle(fontWeight:FontWeight.bold,fontSize:14))]));
  Widget moneyField(String label,TextEditingController c,bool enabled)=>Padding(padding:const EdgeInsets.symmetric(vertical:4),child:TextField(
    controller:c,enabled:enabled,keyboardType:const TextInputType.numberWithOptions(decimal:true),
    inputFormatters:[FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
    decoration:InputDecoration(labelText:label,border:const OutlineInputBorder(),isDense:true),onChanged:(_)=>scheduleFinancialSave()));

  Widget currentTab(){
    final s=session;
    if(s==null)return Center(child:Column(mainAxisSize:MainAxisSize.min,children:[
      const Icon(Icons.inventory_2_outlined,size:60,color:Colors.grey),const Text('لا يوجد جرد مفتوح'),
      FilledButton.icon(onPressed:()=>newSession(),icon:const Icon(Icons.add),label:const Text('بدء جرد جديد'))]));
    final draft=s['status']=='draft',total=n(summary['total_value']);
    final count=(summary['total_items'] as num? ??0).toInt(),counted=(summary['counted_items'] as num? ??0).toInt(),missing=(summary['uncounted_items'] as num? ??0).toInt();
    final cash=n(s['cash_amount']),debts=n(s['debts_total']),toUs=n(s['extra_due_to_us']),fromUs=n(s['extra_due_from_us']),net=total+cash+debts+toUs-fromUs;
    return ListView(padding:const EdgeInsets.all(6),children:[
      Card(margin:const EdgeInsets.only(bottom:6),child:Padding(padding:const EdgeInsets.all(7),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Row(children:[Expanded(child:Text(titleOf(s),style:const TextStyle(fontWeight:FontWeight.bold,fontSize:17))),Chip(label:Text(statusOf(s['status'].toString())))]),
        Text('المحاسب: '+(s['accountant']?.toString()??'غير محدد')),Text('بدء الجرد: '+s['started_at'].toString()),
        if(s['approved_at']!=null)Text('اعتماد الجرد: '+s['approved_at'].toString()),
      ]))),
      Card(color:Theme.of(context).colorScheme.primaryContainer,margin:const EdgeInsets.only(bottom:4),child:Padding(padding:const EdgeInsets.symmetric(horizontal:8,vertical:7),child:Row(
        children:[const Text('ملخص الجرد',style:TextStyle(fontWeight:FontWeight.bold,fontSize:12)),
          const SizedBox(width:8),Expanded(child:SingleChildScrollView(scrollDirection:Axis.horizontal,child:Row(children:[
            Text('القيمة '+money(total),style:const TextStyle(fontSize:11,fontWeight:FontWeight.bold)),
            const SizedBox(width:10),Text('الأصناف '+count.toString(),style:const TextStyle(fontSize:11)),
            const SizedBox(width:10),Text('المجرد '+counted.toString(),style:const TextStyle(fontSize:11)),
            const SizedBox(width:10),Text('المتبقي '+missing.toString(),style:const TextStyle(fontSize:11)),
          ]))),
        ]))),
      Card(margin:const EdgeInsets.only(bottom:6),child:Padding(padding:const EdgeInsets.all(7),child:Column(children:[
        const Align(alignment:Alignment.centerRight,child:Text('الملخص المالي وقت الجرد',style:TextStyle(fontWeight:FontWeight.bold,fontSize:16))),
        moneyField('النقد الموجود',cashCtrl,draft),
        ListTile(dense:true,contentPadding:EdgeInsets.zero,title:const Text('إجمالي الديون المسجلة في التطبيق'),trailing:Text(money(debts))),
        const Divider(height:10),
        Row(children:[const Expanded(child:Text('الديون الإضافية غير المسجلة',style:TextStyle(fontWeight:FontWeight.w600))),
          if(draft)IconButton(visualDensity:VisualDensity.compact,onPressed:()=>editExtraDebt(),icon:const Icon(Icons.person_add_alt_1),tooltip:'إضافة شخص')]),
        ...extraDebts.map((d)=>ListTile(dense:true,visualDensity:VisualDensity.compact,contentPadding:EdgeInsets.zero,
          title:Text(d['person_name'].toString(),style:const TextStyle(fontSize:13)),
          subtitle:Text('له: '+money(d['due_to_us'])+'  •  عليه: '+money(d['due_from_us']),style:const TextStyle(fontSize:11)),
          trailing:draft?PopupMenuButton<String>(onSelected:(v){if(v=='edit')editExtraDebt(d);if(v=='delete')removeExtraDebt(d);},
            itemBuilder:(_)=>const[PopupMenuItem(value:'edit',child:Text('تعديل')),PopupMenuItem(value:'delete',child:Text('حذف'))]):null)),
        if(extraDebts.isEmpty)const Align(alignment:Alignment.centerRight,child:Text('لا توجد ديون إضافية مسجلة',style:TextStyle(color:Colors.grey,fontSize:11))),
        if(extraDebts.isNotEmpty)Align(alignment:Alignment.centerRight,child:Text('الإجمالي — له: '+money(toCtrl.text)+' • عليه: '+money(fromCtrl.text),style:const TextStyle(fontSize:11,fontWeight:FontWeight.w600))),
        if(draft)Align(alignment:Alignment.centerLeft,child:TextButton.icon(onPressed:saveFinancials,icon:const Icon(Icons.save,size:18),label:const Text('حفظ المبالغ'))),
        const Divider(),ListTile(contentPadding:EdgeInsets.zero,title:const Text('صافي الوضع المالي',style:TextStyle(fontWeight:FontWeight.bold)),
          subtitle:const Text('البضاعة + النقد + الديون + له − عليه'),trailing:Text(money(net),style:TextStyle(fontSize:18,fontWeight:FontWeight.bold,color:net>=0?Colors.green:Colors.red))),
        if(!draft)const Text('لقطة تاريخية ثابتة لا تتغير بتغير دفتر الديون.',style:TextStyle(color:Colors.grey,fontSize:11)),
      ]))),
      if(draft)Row(children:[Expanded(child:TextField(controller:searchCtrl,
        decoration:InputDecoration(isDense:true,prefixIcon:const Icon(Icons.search,size:19),labelText:'بحث عن صنف',
          border:const OutlineInputBorder(),suffixIcon:search.isEmpty?null:IconButton(icon:const Icon(Icons.close,size:18),
            onPressed:(){searchCtrl.clear();setState(()=>search='');})),
        onChanged:(v)=>setState(()=>search=v))),
        IconButton.filled(visualDensity:VisualDensity.compact,onPressed:addProductToSession,icon:const Icon(Icons.add),tooltip:'إضافة صنف')]),
      if(draft)Row(children:[
        Expanded(child:DropdownButtonFormField<String>(value:categoryFilter,decoration:const InputDecoration(labelText:'التصنيف',isDense:true),
          items:['الكل',...categories.map((c)=>c['name'].toString()).toSet()].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v)=>setState(()=>categoryFilter=v??'الكل'))),
        const SizedBox(width:8),Expanded(child:DropdownButtonFormField<String>(value:sort,decoration:const InputDecoration(labelText:'الترتيب',isDense:true),
          items:const[DropdownMenuItem(value:'name',child:Text('الاسم')),DropdownMenuItem(value:'category',child:Text('التصنيف')),DropdownMenuItem(value:'value_desc',child:Text('القيمة: الأعلى أولاً')),DropdownMenuItem(value:'value_asc',child:Text('القيمة: الأقل أولاً'))],onChanged:(v)=>setState(()=>sort=v??'name')))]),
      if(visibleItems.isEmpty)Padding(padding:const EdgeInsets.symmetric(vertical:18),child:Center(child:Text(
        items.isEmpty?'لا توجد أصناف في هذا الجرد. أضف صنفاً من الدليل أو من زر الإضافة.':'لا توجد أصناف مطابقة للبحث أو التصنيف.',
        textAlign:TextAlign.center,style:const TextStyle(color:Colors.grey,fontSize:12)))),
      ...visibleItems.map((i)=>InventoryItemCard(key:ValueKey(i['id']),item:i,editable:draft,
        onSave:(c,q,p,note,unitId,unitName,factor)async{final id=s['id'] as int;await InventoryService.updateItem(itemId:i['id'] as int,counted:c,quantity:q,unitCost:p,notes:note,selectedUnitId:unitId,selectedUnitName:unitName,unitConversionFactor:factor);await load(id:id);},
        onInclude:(v)async{final id=s['id'] as int;await InventoryService.setItemIncluded(i['id'] as int,v);await load(id:id);})),
      if(draft)Padding(padding:const EdgeInsets.only(top:6,bottom:8),child:Row(children:[
        Expanded(child:FilledButton.icon(onPressed:approve,icon:const Icon(Icons.verified,size:18),label:const Text('اعتماد الجرد'))),
        const SizedBox(width:8),
        Expanded(child:OutlinedButton.icon(onPressed:deleteDraft,icon:const Icon(Icons.delete_outline,size:18),label:const Text('حذف المسودة'))),
      ])),
    ]);
  }

  Widget productsTab()=>ListView(padding:const EdgeInsets.all(10),children:[
    Row(children:[Expanded(child:Text('دليل الأصناف ('+products.length.toString()+')',style:const TextStyle(fontWeight:FontWeight.bold,fontSize:17))),
      IconButton(onPressed:addCategory,icon:const Icon(Icons.create_new_folder_outlined),tooltip:'تصنيف جديد'),
      FilledButton.icon(onPressed:()=>editProduct(),icon:const Icon(Icons.add),label:const Text('إضافة'))]),
    ...products.map((p){final c=categories.where((x)=>x['id']==p['category_id']).toList(),active=p['is_active']==1;
      return Card(child:ListTile(title:Text(p['name'].toString(),style:TextStyle(color:active?null:Colors.grey)),
        subtitle:Text(p['unit'].toString()+' • '+(c.isEmpty?'غير مصنف':c.first['name'].toString())+' • '+(active?'نشط':'متوقف')),
        trailing:PopupMenuButton<String>(onSelected:(v)async{if(v=='edit')await editProduct(p);if(v=='toggle')await InventoryService.setProductActive(p['id'] as int,!active);await load();},
          itemBuilder:(_)=>[const PopupMenuItem(value:'edit',child:Text('تعديل')),PopupMenuItem(value:'toggle',child:Text(active?'إيقاف':'تفعيل'))])));}),
    const Divider(),const Text('التصنيفات',style:TextStyle(fontWeight:FontWeight.bold)),
    ...categories.map((c)=>ListTile(dense:true,title:Text(c['name'].toString()),leading:const Icon(Icons.category_outlined),
      trailing:IconButton(icon:const Icon(Icons.edit),onPressed:()async{final v=await ask('تعديل التصنيف','اسم التصنيف',initial:c['name'].toString());if(v!=null&&v.isNotEmpty){await InventoryService.saveCategory(v,id:c['id'] as int);await load();}}))),
  ]);


  Future<void> compareDialog() async {
    if (sessions.length < 2) { snack('تحتاج إلى جردين على الأقل للمقارنة'); return; }
    int first = sessions[1]['id'] as int;
    int second = sessions[0]['id'] as int;
    final chosen = await showDialog<List<int>>(context: context, builder: (x) =>
      StatefulBuilder(builder: (x, setD) => Directionality(textDirection: TextDirection.rtl,
        child: AlertDialog(title: const Text('مقارنة جردين'), content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<int>(value: first, decoration: const InputDecoration(labelText: 'الجرد الأول'),
            items: sessions.map((v) => DropdownMenuItem<int>(value: v['id'] as int, child: Text(titleOf(v)))).toList(),
            onChanged: (v) => setD(() => first = v!)),
          DropdownButtonFormField<int>(value: second, decoration: const InputDecoration(labelText: 'الجرد الثاني'),
            items: sessions.map((v) => DropdownMenuItem<int>(value: v['id'] as int, child: Text(titleOf(v)))).toList(),
            onChanged: (v) => setD(() => second = v!)),
        ]), actions: [
          TextButton(onPressed: () => Navigator.pop(x), child: const Text('إلغاء')),
          FilledButton(onPressed: first == second ? null : () => Navigator.pop(x, [first, second]), child: const Text('مقارنة')),
        ]))));
    if (chosen == null) return;
    final result = await InventoryService.compare(chosen[0], chosen[1]);
    if (!mounted) return;
    await showDialog<void>(context: context, builder: (x) => Directionality(textDirection: TextDirection.rtl,
      child: AlertDialog(title: const Text('نتيجة المقارنة'), content: SizedBox(width: double.maxFinite,
        child: ListView(shrinkWrap: true, children: (result['items'] as List<Map<String,dynamic>>).map((item) {
          final diff = item['quantity_difference'] as double?;
          final color = diff == null ? Colors.grey : diff > 0 ? Colors.green : diff < 0 ? Colors.red : Colors.grey;
          final valueDiff = item['value_difference'] as double?;
          return ListTile(dense: true, title: Text(item['name'].toString()),
            subtitle: Text(item['state'].toString() + (diff == null ? '' : ' • فرق الكمية: ' + diff.toStringAsFixed(3)) + (valueDiff == null ? '' : ' • فرق القيمة: ' + valueDiff.toStringAsFixed(2))),
            trailing: diff == null ? null : Text(diff.toStringAsFixed(3), style: TextStyle(color: color, fontWeight: FontWeight.bold)));
        }).toList())), actions: [TextButton(onPressed: () => Navigator.pop(x), child: const Text('إغلاق'))])));
  }

  Widget historyTab()=>ListView(padding:const EdgeInsets.all(10),children:[
    Row(children:[const Expanded(child:Text('سجل الجردات',style:TextStyle(fontWeight:FontWeight.bold,fontSize:17))),IconButton(onPressed:compareDialog,icon:const Icon(Icons.compare_arrows),tooltip:'مقارنة جردين'),FilledButton.icon(onPressed:()=>newSession(),icon:const Icon(Icons.add),label:const Text('جرد جديد'))]),
    ...sessions.map((s){final st=s['status'].toString();return Card(child:ListTile(
      title:Text(titleOf(s)),subtitle:Text(s['started_at'].toString()+' • '+(s['accountant']?.toString()??'غير محدد')+'\\n'+statusOf(st)+' • '+money(s['total_value'])+' ريال'),
      isThreeLine:true,onTap:()async{await load(id:s['id'] as int);if(mounted)DefaultTabController.of(context).animateTo(0);},
      trailing:PopupMenuButton<String>(onSelected:(v)async{if(v=='copy')await newSession(copy:s['id'] as int);if(v=='correct')await newSession(correction:s['id'] as int);if(v=='delete'){await InventoryService.deleteDraft(s['id'] as int);await load();}},
        itemBuilder:(_)=>[const PopupMenuItem(value:'copy',child:Text('نسخ أسماء الأصناف ووحداتها')),if(st!='draft')const PopupMenuItem(value:'correct',child:Text('إنشاء نسخة مصححة')),if(st=='draft')const PopupMenuItem(value:'delete',child:Text('حذف المسودة'))])));}),
  ]);

  Future<void> showDetails(Map<String,dynamic> s)async{
    final sum=await InventoryService.getSummary(s['id'] as int);if(!mounted)return;
    await showDialog<void>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,child:AlertDialog(
      title:Text(titleOf(s)),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('المحاسب: '+s['accountant'].toString()),Text('بدء: '+s['started_at'].toString()),Text('اعتماد: '+s['approved_at'].toString()),
        Text('الأصناف المجردة: '+sum['counted_items'].toString()+' من '+sum['total_items'].toString()),Text('قيمة البضاعة: '+money(s['total_value'])),
        const Divider(),Text('النقد: '+money(s['cash_amount'])),Text('إجمالي الديون: '+money(s['debts_total'])),
        Text('ديون إضافية له: '+money(s['extra_due_to_us'])),Text('ديون إضافية عليه: '+money(s['extra_due_from_us'])),
        Text('صافي الوضع المالي: '+money(s['net_position']),style:const TextStyle(fontWeight:FontWeight.bold)),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(x),child:const Text('إغلاق'))])));
  }
}

class InventoryItemCard extends StatefulWidget{
  final Map<String,dynamic> item;final bool editable;
  final Future<void> Function(bool,double?,double?,String,int?,String,double) onSave;
  final Future<void> Function(bool) onInclude;
  const InventoryItemCard({super.key,required this.item,required this.editable,required this.onSave,required this.onInclude});
  @override State<InventoryItemCard> createState()=>_InventoryItemCardState();
}
class _InventoryItemCardState extends State<InventoryItemCard>{
  late final TextEditingController qty,cost,notes;bool counted=false,busy=false;Timer? autoSaveTimer; int? selectedUnitId; Map<String,dynamic>? selectedUnit;
  double? parse(String s)=>double.tryParse(s.trim().replaceAll(',','.'));
  @override void initState(){super.initState();final i=widget.item;counted=i['quantity_status']=='counted';qty=TextEditingController(text:i['quantity']?.toString()??'');cost=TextEditingController(text:i['unit_cost']?.toString()??'');notes=TextEditingController(text:i['notes']?.toString()??'');final units=(i['available_units'] as List? ?? const []).cast<Map<String,dynamic>>();if(units.isNotEmpty){selectedUnit=units.cast<Map<String,dynamic>?>().firstWhere((u)=>u?['id']==i['selected_unit_id'],orElse:()=>units.first);selectedUnitId=selectedUnit?['id'] as int?;} }
  @override void dispose(){autoSaveTimer?.cancel();qty.dispose();cost.dispose();notes.dispose();super.dispose();}
  void scheduleAutoSave(){autoSaveTimer?.cancel();if(!widget.editable||widget.item['included']!=1)return;if(counted&&(parse(qty.text)==null||parse(cost.text)==null))return;autoSaveTimer=Timer(const Duration(milliseconds:1100),(){if(mounted)save();});}
  Future<bool> confirm(String heading,String message)async=>await showDialog<bool>(context:context,builder:(x)=>Directionality(textDirection:TextDirection.rtl,child:AlertDialog(
    title:Text(heading),content:Text(message),actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:const Text('مراجعة')),FilledButton(onPressed:()=>Navigator.pop(x,true),child:const Text('تأكيد'))])))==true;
  Future<void> save()async{
    autoSaveTimer?.cancel();
    final q=counted?parse(qty.text):null,p=parse(cost.text);
    if(counted&&(q==null||q<0||p==null||p<0)){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('أدخل كمية وسعر تكلفة صحيحين')));return;}
    final old=widget.item['unit_cost']==null?null:(widget.item['unit_cost'] as num).toDouble();
    if(old!=null&&p!=null&&old!=p&&!await confirm('تغيير سعر التكلفة','السعر السابق '+old.toString()+' والجديد '+p.toString()+'. هل تؤكد؟'))return;
    final prev=widget.item['previous_unit_cost']==null?null:(widget.item['previous_unit_cost'] as num).toDouble();
    if(prev!=null&&prev>0&&p!=null&&((p-prev).abs()/prev)>=.20&&!await confirm('تنبيه اختلاف السعر','السعر السابق '+prev.toString()+' والجديد '+p.toString()+'. الاختلاف 20% أو أكثر. هل تؤكد؟'))return;
    setState(()=>busy=true);try{await widget.onSave(counted,q,p,notes.text,selectedUnitId,selectedUnit?['unit_name']?.toString()??widget.item['unit'].toString(),(selectedUnit?['conversion_factor'] as num?)?.toDouble()??1);}finally{if(mounted)setState(()=>busy=false);}
  }
  @override Widget build(BuildContext context){
    final i=widget.item,included=i['included']==1,done=i['quantity_status']=='counted';
    return Card(margin:const EdgeInsets.only(bottom:3),child:Padding(padding:const EdgeInsets.fromLTRB(6,3,6,4),child:Column(
      mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
        Row(children:[
          Expanded(child:Text(i['product_name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis,
            style:const TextStyle(fontWeight:FontWeight.bold,fontSize:12))),
          Text(i['category_name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.grey,fontSize:9)),
          if(widget.editable)SizedBox(width:30,height:30,child:Checkbox(visualDensity:VisualDensity.compact,value:included,onChanged:(v)=>widget.onInclude(v??false))),
        ]),
        Row(children:[
          Expanded(child:Text(i['unit'].toString()+(i['previous_unit_cost']==null?'':' • السابق '+i['previous_unit_cost'].toString()),
            maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:10,color:Colors.grey))),
          if(!widget.editable)Text(done?'الكمية: '+i['quantity'].toString()+' • السعر: '+i['unit_cost'].toString()+' • القيمة: '+i['total_value'].toString():'لم يتم جرد الصنف',style:const TextStyle(fontSize:10)),
        ]),
        if(widget.editable)...[
          Row(children:[
            SizedBox(width:105,child:Row(children:[
              SizedBox(width:25,height:25,child:Checkbox(visualDensity:VisualDensity.compact,value:counted,onChanged:included?(v){setState(()=>counted=v??false);scheduleAutoSave();}:null)),
              const Expanded(child:Text('تم الجرد',style:TextStyle(fontSize:10))),
            ])),
            if ((i['available_units'] as List? ?? const []).length > 1)
              SizedBox(width:92,height:38,child:DropdownButtonFormField<int>(
                value:selectedUnitId,
                decoration:const InputDecoration(labelText:'الوحدة',isDense:true,border:OutlineInputBorder(),contentPadding:EdgeInsets.symmetric(horizontal:5,vertical:7)),
                items:(i['available_units'] as List).map((u)=>DropdownMenuItem<int>(value:u['id'] as int,child:Text(u['unit_name'].toString(),overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:11)))).toList(),
                onChanged:included?(v){setState((){selectedUnitId=v;selectedUnit=(i['available_units'] as List).cast<Map<String,dynamic>>().firstWhere((u)=>u['id']==v);});scheduleAutoSave();}:null)),
            Expanded(child:SizedBox(height:38,child:TextField(controller:qty,enabled:included,keyboardType:const TextInputType.numberWithOptions(decimal:true),
              inputFormatters:[FilteringTextInputFormatter.allow(RegExp(r'^\\d*\\.?\\d{0,3}'))],
              decoration:InputDecoration(labelText:'الكمية',hintText:'عدد '+(selectedUnit?['unit_name']?.toString()??i['unit'].toString()),border:const OutlineInputBorder(),isDense:true,contentPadding:const EdgeInsets.symmetric(horizontal:7,vertical:8)),
              style:const TextStyle(fontSize:12),onChanged:(_)=>scheduleAutoSave()))),
            const SizedBox(width:5),
            Expanded(child:SizedBox(height:38,child:TextField(controller:cost,enabled:included,keyboardType:const TextInputType.numberWithOptions(decimal:true),
              inputFormatters:[FilteringTextInputFormatter.allow(RegExp(r'^\\d*\\.?\\d{0,2}'))],
              decoration:InputDecoration(labelText:'تكلفة '+(selectedUnit?['unit_name']?.toString()??i['unit'].toString()),border:const OutlineInputBorder(),isDense:true,contentPadding:const EdgeInsets.symmetric(horizontal:7,vertical:8)),
              style:const TextStyle(fontSize:12),onChanged:(_)=>scheduleAutoSave()))),
            SizedBox(width:34,height:30,child:IconButton(padding:EdgeInsets.zero,visualDensity:VisualDensity.compact,onPressed:busy||!included?null:save,
              icon:busy?const SizedBox(width:13,height:13,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.save_outlined,size:18))),
          ]),
          SizedBox(height:32,child:TextField(controller:notes,decoration:const InputDecoration(labelText:'ملاحظة',border:OutlineInputBorder(),isDense:true,contentPadding:EdgeInsets.symmetric(horizontal:7,vertical:5)),
            style:const TextStyle(fontSize:10),onChanged:(_)=>scheduleAutoSave())),
        ],
      ])));
  }
}

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT
