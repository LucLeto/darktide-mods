--- Boss Health Fix's DMF localization table for all twelve supported languages.
-- Returns a table from localization id to a table of texts by language code; DMF resolves
-- `mod:localize(id)` against it. Holds only the mod name and description. Diagnostic log lines are
-- developer output and stay in English.
--
-- Loaded by DMF as `mod_localization`, as declared in `BossHealthFix.mod`.
-- module: BossHealthFix_localization
-- author: LucLeto
return {
    mod_name = {
        en = "Boss Health Fix",
        fr = "Boss Health Fix",
        de = "Boss Health Fix",
        it = "Boss Health Fix",
        es = "Boss Health Fix",
        pl = "Boss Health Fix",
        ["pt-br"] = "Boss Health Fix",
        ru = "Boss Health Fix",
        ja = "Boss Health Fix",
        ko = "Boss Health Fix",
        ["zh-cn"] = "Boss Health Fix",
        ["zh-tw"] = "Boss Health Fix",
    },
    mod_description = {
        en = "Removes stale boss entries from the boss health bar before it updates. Up to Darktide 1.13.4 they could crash the game, mostly as a non-host client, when several bosses died or despawned in quick succession. Since 1.14.0 they no longer crash the game but can leave a stale bar behind and cause errors in other boss health bar mods. Living bosses and the vanilla bars are unchanged.",
        fr = "Retire les entrées de boss obsolètes de la barre de vie des boss avant sa mise à jour. Jusqu'à Darktide 1.13.4, elles pouvaient faire planter le jeu, surtout en tant que client non hôte, lorsque plusieurs boss mouraient ou disparaissaient en peu de temps. Depuis la 1.14.0, elles ne font plus planter le jeu, mais peuvent laisser une barre obsolète à l'écran et provoquer des erreurs dans d'autres mods de barre de vie des boss. Les boss vivants et les barres d'origine restent inchangés.",
        de = "Entfernt veraltete Boss-Einträge aus der Boss-Lebensleiste, bevor sie aktualisiert wird. Bis Darktide 1.13.4 konnten sie das Spiel zum Absturz bringen, vor allem als Client ohne Host-Rolle, wenn mehrere Bosse kurz nacheinander starben oder verschwanden. Seit 1.14.0 bringen sie das Spiel nicht mehr zum Absturz, können aber eine veraltete Leiste zurücklassen und Fehler in anderen Mods für die Boss-Lebensleiste verursachen. Lebende Bosse und die originalen Leisten bleiben unverändert.",
        it = "Rimuove le voci dei boss non più valide dalla barra della salute dei boss prima del suo aggiornamento. Fino a Darktide 1.13.4 potevano causare un arresto anomalo del gioco, soprattutto come client non host, quando più boss morivano o scomparivano in rapida successione. Dalla 1.14.0 non causano più arresti anomali, ma possono lasciare una barra non aggiornata e provocare errori in altre mod per la barra della salute dei boss. I boss vivi e le barre originali restano invariati.",
        es = "Elimina las entradas de jefes obsoletas de la barra de vida de los jefes antes de que se actualice. Hasta Darktide 1.13.4 podían provocar un cierre inesperado del juego, sobre todo como cliente que no es anfitrión, cuando varios jefes morían o desaparecían en poco tiempo. Desde la 1.14.0 ya no cierran el juego, pero pueden dejar una barra obsoleta en pantalla y causar errores en otros mods de la barra de vida de los jefes. Los jefes vivos y las barras originales no cambian.",
        pl = "Usuwa nieaktualne wpisy bossów z paska zdrowia bossów przed jego aktualizacją. Do Darktide 1.13.4 mogły powodować awarię gry, głównie jako klient niebędący hostem, gdy kilku bossów ginęło lub znikało w krótkim odstępie czasu. Od wersji 1.14.0 nie powodują już awarii gry, ale mogą pozostawić nieaktualny pasek i wywoływać błędy w innych modach paska zdrowia bossów. Żywi bossowie i oryginalne paski pozostają bez zmian.",
        ["pt-br"] = "Remove entradas de chefes obsoletas da barra de vida dos chefes antes que ela seja atualizada. Até o Darktide 1.13.4, elas podiam travar o jogo, principalmente como cliente que não é o anfitrião, quando vários chefes morriam ou desapareciam em sequência rápida. Desde a 1.14.0, elas não travam mais o jogo, mas podem deixar uma barra obsoleta na tela e causar erros em outros mods da barra de vida dos chefes. Chefes vivos e as barras originais não são alterados.",
        ru = "Удаляет устаревшие записи боссов из полосы здоровья боссов перед её обновлением. До Darktide 1.13.4 они могли вызывать вылет игры, в основном у клиента без роли хоста, когда несколько боссов погибали или исчезали в быстрой последовательности. Начиная с 1.14.0 они больше не вызывают вылет, но могут оставлять устаревшую полосу и вызывать ошибки в других модах для полосы здоровья боссов. Живые боссы и оригинальные полосы не изменяются.",
        ja = "ボス体力バーが更新される前に、無効になったボスの項目を取り除きます。Darktide 1.13.4までは、複数のボスが短時間に倒れたり消えたりした際に、主にホスト以外のクライアントでゲームがクラッシュすることがありました。1.14.0以降はクラッシュしなくなりましたが、古いバーが残ったり、ほかのボス体力バーMODでエラーが発生したりすることがあります。生存中のボスとオリジナルのバーは変わりません。",
        ko = "보스 체력 바가 갱신되기 전에 더 이상 유효하지 않은 보스 항목을 제거합니다. Darktide 1.13.4까지는 여러 보스가 짧은 시간 안에 죽거나 사라질 때, 주로 호스트가 아닌 클라이언트에서 게임이 충돌할 수 있었습니다. 1.14.0부터는 더 이상 충돌하지 않지만, 오래된 바가 남거나 다른 보스 체력 바 모드에서 오류가 발생할 수 있습니다. 살아 있는 보스와 원래 체력 바는 그대로 유지됩니다.",
        ["zh-cn"] = "在首领生命条更新之前移除已失效的首领条目。在 Darktide 1.13.4 及之前的版本中，当多个首领在短时间内死亡或消失时，这些条目可能导致游戏崩溃（主要发生在非主机客户端）。自 1.14.0 起，它们不再导致崩溃，但可能残留过期的生命条，并导致其他首领生命条模组出错。存活的首领和原版生命条保持不变。",
        ["zh-tw"] = "在首領生命條更新之前移除已失效的首領條目。在 Darktide 1.13.4 及之前的版本中，當多個首領在短時間內死亡或消失時，這些條目可能導致遊戲崩潰（主要發生在非主機用戶端）。自 1.14.0 起，它們不再導致崩潰，但可能殘留過期的生命條，並導致其他首領生命條模組出錯。存活的首領和原版生命條保持不變。",
    },
}
