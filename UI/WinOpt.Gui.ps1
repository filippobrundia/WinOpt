#Requires -Version 5.1
<#
  WinOpt - UI\WinOpt.Gui.ps1
  TASK 20 - GUI nativa (PowerShell + WPF/XAML, nessuna dipendenza esterna).

  PRINCIPIO: "Complexity stays in the engine, not in the user interface."
  Ogni pulsante chiama ESATTAMENTE le stesse funzioni backend usate da
  WinOpt.ps1 (CLI) - nessuna logica di ottimizzazione/decisione qui
  dentro, solo presentazione e orchestrazione dell'interazione.

  RESPONSIVENESS (TASK 20 §20): le operazioni potenzialmente lunghe
  (Diagnostics, Maintenance, installazioni Software, transizioni profilo)
  vengono eseguite in un Runspace separato dal thread UI - la finestra
  resta reattiva, un'etichetta "In corso..." e la durata vengono mostrate,
  l'aggiornamento della UI al termine avviene in modo thread-safe tramite
  il Dispatcher di WPF.

  SCOPE DICHIARATO (v1): la Home e' pienamente funzionante e cablata al
  backend reale; ogni pulsante esegue l'azione corrispondente e mostra il
  risultato nel pannello di output condiviso - stessa profondita'
  funzionale della CLI, presentata in una singola finestra invece di menu
  testuali multipli annidati. Schermate dedicate multi-pannello per ogni
  sezione (es. selezione grafica multi-riga del catalogo Software) sono
  un affinamento futuro, non necessario per una GUI funzionante e onesta -
  vedi l'elenco di scope nell'output finale del TASK 20.
#>

[CmdletBinding()]
param([switch]$Advanced)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$Script:WOU_ROOT = Split-Path -Path $PSScriptRoot -Parent
. (Join-Path $WOU_ROOT 'Core\Version.ps1')
. (Join-Path $WOU_ROOT 'Core\StateStore.ps1')
. (Join-Path $WOU_ROOT 'Core\AdoptionStore.ps1')
. (Join-Path $WOU_ROOT 'Core\RestoreEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\VerifyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PolicyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PlanExecutor.ps1')
. (Join-Path $WOU_ROOT 'Core\ProfileTransitionOrchestrator.ps1')
. (Join-Path $WOU_ROOT 'Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $WOU_ROOT 'Core\HardwareDetect.ps1')
. (Join-Path $WOU_ROOT 'Core\ProfileDomainRegistry.ps1')
. (Join-Path $WOU_ROOT 'Domains\WindowsUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\EdgeUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
. (Join-Path $WOU_ROOT 'Diagnostics\DiagnosticsEngine.ps1')
. (Join-Path $WOU_ROOT 'Diagnostics\ReportExport.ps1')
. (Join-Path $WOU_ROOT 'Domains\AppxDebloatDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\StartupOptimizerDomain.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\MaintenanceEngine.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\DeepVerify.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\CleanActions.ps1')
. (Join-Path $WOU_ROOT 'Domains\OneDriveDomain.ps1')
. (Join-Path $WOU_ROOT 'State\MachineFingerprint.ps1')
. (Join-Path $WOU_ROOT 'State\StateMigration.ps1')
. (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')
. (Join-Path $WOU_ROOT 'Logs\Logging.ps1')

$Script:WOU_STATE_DATA_ROOT = Join-Path $WOU_ROOT 'State\Data'
$Script:WOU_ADOPTION_ROOT   = Join-Path $WOU_STATE_DATA_ROOT 'Adoption'
$Script:WOU_PENDING_ROOT    = Join-Path $WOU_STATE_DATA_ROOT 'Pending'
$Script:WOU_HISTORY_ROOT    = Join-Path $WOU_STATE_DATA_ROOT 'History'
$Script:WOU_LOGS_ROOT       = Join-Path $WOU_ROOT 'Logs\Data'
$Script:WOU_STATE_PATH      = Join-Path $WOU_STATE_DATA_ROOT 'winopt.state.json'
$Script:WOU_KNOWN_PROFILES  = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')
$Script:WOU_LAST_HARDWARE_REPORT = $null   # popolato da Update-WouHardwareSummary all'avvio

# Preflight (stessa logica di WinOpt.ps1 - MAI duplicata concettualmente,
# solo replicata perche' GUI e CLI sono due processi separati che
# condividono lo stesso backend, non lo stesso processo).
Invoke-WouLogRotation -LogsRoot $Script:WOU_LOGS_ROOT
Invoke-WouStatePreflightCheck -StatePath $Script:WOU_STATE_PATH | Out-Null
Initialize-WinOptState -Path $Script:WOU_STATE_PATH | Out-Null


[xml]$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt" Height="760" Width="1040" MinHeight="600" MinWidth="900"
        WindowStartupLocation="CenterScreen" Background="{DynamicResource WouBackground}">
  <Window.Resources>
    <!-- TASK 1.1 RC1 (restyling reale): card con icona circolare
         colorata per categoria, accent bar, hover state (ombra +
         bordo). Nessun ControlTemplate sui controlli interattivi
         (Button/CheckBox) - solo contenitori visivi, per non rischiare
         di alterare il comportamento nativo su Windows PowerShell
         5.1/WPF non verificabile in ambiente di sviluppo. -->
    <Style x:Key="CardStyle" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource WouSurface}"/>
      <Setter Property="CornerRadius" Value="14"/>
      <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="16"/>
      <Setter Property="Margin" Value="0,0,12,12"/>
      <Setter Property="Effect">
        <Setter.Value>
          <DropShadowEffect Color="{DynamicResource WouCardShadowColor}" Direction="270" ShadowDepth="1" BlurRadius="6" Opacity="0.18"/>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="BorderBrush" Value="{DynamicResource WouAccent}"/>
          <Setter Property="Effect">
            <Setter.Value>
              <DropShadowEffect Color="{DynamicResource WouCardShadowColor}" Direction="270" ShadowDepth="2" BlurRadius="10" Opacity="0.35"/>
            </Setter.Value>
          </Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="CardTitleStyle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="CardSubtitleStyle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Foreground" Value="{DynamicResource WouTextSecondary}"/>
      <Setter Property="Margin" Value="0,0,0,10"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="CardButtonStyle" TargetType="Button">
      <Setter Property="Height" Value="30"/>
      <Setter Property="Margin" Value="0,0,0,6"/>
      <Setter Property="Padding" Value="10,0"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Background" Value="{DynamicResource WouButtonBackground}"/>
      <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <!-- TASK 1.1 RC2/FINAL UI PASS: stati hover/pressed/disabled/focus
           espliciti su OGNI pulsante, ORA risolti da DynamicResource
           (si adattano al tema Light/Dark automaticamente) -
           ControlTemplate minimale (Border+ContentPresenter), mai un
           template complesso che rischi comportamenti imprevisti su
           Windows PowerShell 5.1/WPF non verificabile in questo
           ambiente. -->
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="ButtonBorder" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="6" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"
                                 VerticalAlignment="Center" Margin="{TemplateBinding Padding}"
                                 RecognizesAccessKey="True"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="ButtonBorder" Property="Background" Value="{DynamicResource WouButtonHover}"/>
                <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{DynamicResource WouAccent}"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="ButtonBorder" Property="Background" Value="{DynamicResource WouButtonPressed}"/>
              </Trigger>
              <Trigger Property="IsFocused" Value="True">
                <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{DynamicResource WouAccent}"/>
                <Setter TargetName="ButtonBorder" Property="BorderThickness" Value="2"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="ButtonBorder" Property="Background" Value="{DynamicResource WouButtonDisabled}"/>
                <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
                <Setter Property="Foreground" Value="{DynamicResource WouTextSecondary}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="IconCircleStyle" TargetType="Border">
      <Setter Property="Width" Value="40"/>
      <Setter Property="Height" Value="40"/>
      <Setter Property="CornerRadius" Value="20"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
    </Style>
    <Style x:Key="IconTextStyle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="19"/>
      <Setter Property="HorizontalAlignment" Value="Center"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
  </Window.Resources>
  <Grid Margin="18">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>

    <TextBlock Grid.Row="0" Text="WinOpt" FontSize="28" FontWeight="Bold" Foreground="{DynamicResource WouTextPrimary}" Margin="0,0,0,4"/>

    <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,14">
      <TextBlock Name="StatusText" Text="Caricamento stato..." VerticalAlignment="Center" Foreground="{DynamicResource WouTextSecondary}" Margin="0,0,20,0"/>
      <TextBlock Name="HardwareText" Text="HardwareDetect: in caricamento..." VerticalAlignment="Center" Foreground="{DynamicResource WouAccent}" Margin="0,0,20,0"/>
      <TextBlock Name="ProgressText" Text="" Foreground="DarkOrange" VerticalAlignment="Center" Margin="0,0,20,0"/>
      <Button Name="BtnAbout" Content="Informazioni" HorizontalAlignment="Left" Height="24" Padding="10,0"
              Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
    </StackPanel>

    <Grid Grid.Row="2">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="360"/>
      </Grid.ColumnDefinitions>

      <ScrollViewer Grid.Column="0" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="0,0,4,0">
        <StackPanel>
          <!-- Riga 1: Ottimizza (blu) / Controllo PC (verde) -->
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF3B82F6">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFDBEAFE">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Polygon Points="10,2 16,12 4,12" Fill="#FF2563EB"/>
                      <Rectangle Canvas.Left="7" Canvas.Top="12" Width="6" Height="6" Fill="#FF2563EB"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="Ottimizza" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Profilo di sistema in un gesto." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnOptimizePerf" Content="PERFORMANCE" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnOptimizeBal" Content="BALANCED" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnOptimizeAgg" Content="AGGRESSIVE" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
            <Border Grid.Column="1" Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF10B981">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFD1FAE5">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Polyline Points="3,10 8,15 17,4" Stroke="#FF059669" StrokeThickness="2.5" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="Controllo PC" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Diagnostica in sola lettura." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnQuickCheck" Content="Quick Check" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnFullAudit" Content="Full Audit" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
                <Button Name="BtnMemoryDiagnostic" Content="Test memoria RAM" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnExportReport" Content="Esporta report" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
          </Grid>

          <!-- Riga 2: Manutenzione (arancione) / Software (viola) -->
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FFF59E0B">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFFEF3C7">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Line X1="3" Y1="17" X2="17" Y2="3" Stroke="#FFB45309" StrokeThickness="3" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                      <Ellipse Canvas.Left="12" Canvas.Top="1" Width="6" Height="6" Stroke="#FFB45309" StrokeThickness="2" Fill="Transparent"/>
                      <Ellipse Canvas.Left="1" Canvas.Top="12" Width="6" Height="6" Stroke="#FFB45309" StrokeThickness="2" Fill="Transparent"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="Manutenzione" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Riparazioni proposte, mai automatiche." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnMaintenance" Content="Repair / Maintenance" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
            <Border Grid.Column="1" Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF8B5CF6">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFEDE9FE">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Rectangle Canvas.Left="3" Canvas.Top="6" Width="14" Height="11" Stroke="#FF7C3AED" StrokeThickness="2" Fill="Transparent"/>
                      <Line X1="3" Y1="10" X2="17" Y2="10" Stroke="#FF7C3AED" StrokeThickness="2"/>
                      <Polyline Points="7,6 7,3 13,3 13,6" Stroke="#FF7C3AED" StrokeThickness="2" Fill="Transparent"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="Software" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Installa e rimuovi con conferma." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnSoftware" Content="Software" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
          </Grid>

          <!-- Riga 3: Browser (azzurro, Edge+Firefox) / Windows UIUX (indaco) -->
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF0EA5E9">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFE0F2FE">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Ellipse Canvas.Left="2" Canvas.Top="2" Width="16" Height="16" Stroke="#FF0284C7" StrokeThickness="2" Fill="Transparent"/>
                      <Ellipse Canvas.Left="7" Canvas.Top="2" Width="6" Height="16" Stroke="#FF0284C7" StrokeThickness="1.5" Fill="Transparent"/>
                      <Line X1="2" Y1="10" X2="18" Y2="10" Stroke="#FF0284C7" StrokeThickness="1.5"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="Browser" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Edge e Firefox, stessa logica." Style="{StaticResource CardSubtitleStyle}"/>
                <TextBlock Text="Edge" FontSize="11" FontWeight="SemiBold" Foreground="#FF6B7280" Margin="0,0,0,4"/>
                <Button Name="BtnEdgeUiuxApply" Content="APPLY" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnEdgeUiuxRevert" Content="REVERT" Style="{StaticResource CardButtonStyle}"/>
                <TextBlock Text="Firefox" FontSize="11" FontWeight="SemiBold" Foreground="#FF6B7280" Margin="0,6,0,4"/>
                <Button Name="BtnFirefoxStatus" Content="STATUS" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnFirefoxApply" Content="APPLY" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnFirefoxRevert" Content="REVERT" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
            <Border Grid.Column="1" Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF6366F1">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFE0E7FF">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Rectangle Canvas.Left="2" Canvas.Top="3" Width="16" Height="14" Stroke="#FF4F46E5" StrokeThickness="2" Fill="Transparent"/>
                      <Line X1="2" Y1="7" X2="18" Y2="7" Stroke="#FF4F46E5" StrokeThickness="2"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="Windows UIUX" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Interfaccia alleggerita, reversibile." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnWinUiuxApply" Content="APPLY" Style="{StaticResource CardButtonStyle}"/>
                <Button Name="BtnWinUiuxRevert" Content="REVERT" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
          </Grid>

          <!-- Riga 4: OneDrive (azzurro cielo) / History (grigio) -
               TASK 1.1 ULTIMO PASS UI (requisito esplicito): UniformGrid
               garantisce stessa larghezza E stessa altezza per
               COSTRUZIONE (mai una Height impostata a mano), non solo
               visivamente simile. -->
          <UniformGrid Columns="2" Rows="1">
            <Border Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF38BDF8" VerticalAlignment="Stretch">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFE0F7FF">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Ellipse Canvas.Left="2" Canvas.Top="8" Width="8" Height="7" Fill="#FF0EA5E9"/>
                      <Ellipse Canvas.Left="7" Canvas.Top="5" Width="9" Height="9" Fill="#FF0EA5E9"/>
                      <Ellipse Canvas.Left="12" Canvas.Top="9" Width="6" Height="6" Fill="#FF0EA5E9"/>
                      <Rectangle Canvas.Left="4" Canvas.Top="11" Width="13" Height="4" Fill="#FF0EA5E9"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="OneDrive" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Sincronizzazione, verificata dopo ogni azione." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnOneDrive" Content="OneDrive" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
            <Border Style="{StaticResource CardStyle}" BorderThickness="0,0,0,3" BorderBrush="#FF6B7280" VerticalAlignment="Stretch">
              <StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <Border Style="{StaticResource IconCircleStyle}" Background="#FFE5E7EB">
                    <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                      <Ellipse Canvas.Left="2" Canvas.Top="2" Width="16" Height="16" Stroke="#FF6B7280" StrokeThickness="2" Fill="Transparent"/>
                      <Line X1="10" Y1="10" X2="10" Y2="5" Stroke="#FF6B7280" StrokeThickness="2" StrokeStartLineCap="Round"/>
                      <Line X1="10" Y1="10" X2="14" Y2="12" Stroke="#FF6B7280" StrokeThickness="2" StrokeStartLineCap="Round"/>
                    </Canvas></Viewbox>
                  </Border>
                  <TextBlock Text="History" Style="{StaticResource CardTitleStyle}"/>
                </StackPanel>
                <TextBlock Text="Cosa e' stato fatto, e cosa si puo' ripristinare." Style="{StaticResource CardSubtitleStyle}"/>
                <Button Name="BtnHistory" Content="History" Style="{StaticResource CardButtonStyle}" Margin="0,0,0,0"/>
              </StackPanel>
            </Border>
          </UniformGrid>
        </StackPanel>
      </ScrollViewer>

      <Border Grid.Column="1" Style="{StaticResource CardStyle}" Margin="4,0,0,12" Padding="0" BorderThickness="0,0,0,3" BorderBrush="#FF1F2937">
        <Grid Margin="16">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
          </Grid.RowDefinitions>
          <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,10">
            <Border Style="{StaticResource IconCircleStyle}" Background="#FFE5E7EB">
              <Viewbox Width="20" Height="20"><Canvas Width="20" Height="20">
                <Rectangle Canvas.Left="3" Canvas.Top="2" Width="14" Height="16" Stroke="#FF374151" StrokeThickness="2" Fill="Transparent"/>
                <Line X1="6" Y1="7" X2="14" Y2="7" Stroke="#FF374151" StrokeThickness="1.5"/>
                <Line X1="6" Y1="11" X2="14" Y2="11" Stroke="#FF374151" StrokeThickness="1.5"/>
                <Line X1="6" Y1="15" X2="11" Y2="15" Stroke="#FF374151" StrokeThickness="1.5"/>
              </Canvas></Viewbox>
            </Border>
            <TextBlock Text="Cosa ho fatto" Style="{StaticResource CardTitleStyle}"/>
          </StackPanel>
          <!-- TASK 1.1 ULTIMO PASS UI (requisito esplicito): "Cosa ho
               fatto" mostra SOLO il risultato dell'ULTIMA azione
               eseguita - mai una cronologia (quella e' il pulsante
               "Cronologia" dedicato, sotto). SEMPRE replace, mai
               prepend - mai un output stale lasciato sopra un
               risultato piu' recente. Sempre visibile (mai Collapsed),
               con un testo di default onesto quando non c'e' ancora
               nulla da mostrare. -->
          <TextBlock Grid.Row="1" Name="CurrentOutputText" Text="Nessuna azione ancora eseguita." TextWrapping="Wrap"
                     FontSize="12" Foreground="{DynamicResource WouTextPrimary}" Margin="0,0,0,10"/>
          <!-- TASK 1.1 ULTIMO PASS UI (requisito esplicito): tre
               accessi distinti e separati concettualmente - Mostra
               dettagli (dettagli tecnici della SOLA ultima azione,
               collassati di default), Cronologia (operazioni
               precedenti, riusa lo stesso meccanismo di History gia'
               esistente - mai un secondo sistema History), Apri log
               (il file di log tecnico REALE della sessione corrente,
               con l'app predefinita di Windows). -->
          <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,0,0,8">
            <Button Name="BtnShowDetails" Content="Mostra dettagli" HorizontalAlignment="Left"
                    Height="26" Padding="10,0" Margin="0,0,8,0" Style="{StaticResource CardButtonStyle}"/>
            <Button Name="BtnCronologia" Content="Cronologia" HorizontalAlignment="Left"
                    Height="26" Padding="10,0" Margin="0,0,8,0" Style="{StaticResource CardButtonStyle}"/>
            <Button Name="BtnApriLog" Content="Apri log" HorizontalAlignment="Left"
                    Height="26" Padding="10,0" Margin="0,0,0,0" Style="{StaticResource CardButtonStyle}"/>
          </StackPanel>
          <TextBox Name="OutputBox" Grid.Row="3" IsReadOnly="True" TextWrapping="Wrap" BorderThickness="0"
                    VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"
                    Background="Transparent" Foreground="{DynamicResource WouTextSecondary}" Visibility="Collapsed"/>
        </Grid>
      </Border>
    </Grid>
  </Grid>
</Window>
'@


$reader = New-Object System.Xml.XmlNodeReader $Xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
$window.Title = "WinOpt $(Get-WouVersion -RootPath $Script:WOU_ROOT)"

# TASK FINAL POLISH (requisito esplicito): icona originale WinOpt al
# posto di quella generica di PowerShell ereditata dal processo -
# caricata da file (mai un'icona incorporata come risorsa compilata,
# dato che questo e' uno script, non un eseguibile), con fallback
# silenzioso se il file non fosse presente per qualche motivo (mai un
# crash della Home per un dettaglio puramente estetico). Riusata anche
# per i dialog secondari, dove supportato.
try {
    $iconPath = Join-Path $Script:WOU_ROOT 'Assets\WinOpt.ico'
    if (Test-Path -LiteralPath $iconPath) {
        $Script:WOU_APP_ICON = New-Object System.Windows.Media.Imaging.BitmapImage
        $Script:WOU_APP_ICON.BeginInit()
        $Script:WOU_APP_ICON.UriSource = New-Object System.Uri($iconPath, [System.UriKind]::Absolute)
        $Script:WOU_APP_ICON.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $Script:WOU_APP_ICON.EndInit()
        $window.Icon = $Script:WOU_APP_ICON
    }
} catch { }

# ─────────────────────────────────────────────────────────────────────────
# TASK 1.1 FINAL UI PASS - tema Light/Dark AUTOMATICO dal tema di
# Windows (mai un toggle manuale in questa versione). Palette
# CENTRALIZZATA (ResourceDictionary, DynamicResource) - mai colori
# hardcoded sparsi nel resto del codice per le superfici/testo/bottoni
# principali. WinOpt SEGUE Windows, non decide da solo.
# ─────────────────────────────────────────────────────────────────────────
function Get-WouWindowsThemePreference {
    <#
      Legge HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\
      Personalize\AppsUseLightTheme - 1=Light, 0=Dark. Se la chiave
      manca o non e' leggibile per qualunque motivo, fallback ESPLICITO
      a 'Light' (mai un'eccezione visibile, mai un valore indovinato).
    #>
    try {
        $value = Get-ItemPropertyValue -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop
        if ($value -eq 0) { return 'Dark' }
        return 'Light'
    } catch {
        return 'Light'
    }
}

$Script:WOU_LIGHT_PALETTE_XAML = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <SolidColorBrush x:Key="WouBackground" Color="#FFEFF1F5"/>
  <SolidColorBrush x:Key="WouSurface" Color="#FFFFFFFF"/>
  <SolidColorBrush x:Key="WouSurfaceAlt" Color="#FFF8FAFC"/>
  <SolidColorBrush x:Key="WouBorder" Color="#FFD9DEE7"/>
  <SolidColorBrush x:Key="WouTextPrimary" Color="#FF1F2937"/>
  <SolidColorBrush x:Key="WouTextSecondary" Color="#FF667085"/>
  <SolidColorBrush x:Key="WouAccent" Color="#FF3B82F6"/>
  <SolidColorBrush x:Key="WouSuccess" Color="#FF10B981"/>
  <SolidColorBrush x:Key="WouWarning" Color="#FFF59E0B"/>
  <SolidColorBrush x:Key="WouError" Color="#FFDC2626"/>
  <SolidColorBrush x:Key="WouButtonBackground" Color="#FFF3F4F6"/>
  <SolidColorBrush x:Key="WouButtonHover" Color="#FFE5E7EB"/>
  <SolidColorBrush x:Key="WouButtonPressed" Color="#FFD1D5DB"/>
  <SolidColorBrush x:Key="WouButtonDisabled" Color="#FFF9FAFB"/>
  <Color x:Key="WouCardShadowColor">#FF9AA3B2</Color>
</ResourceDictionary>
'@

$Script:WOU_DARK_PALETTE_XAML = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <SolidColorBrush x:Key="WouBackground" Color="#FF111418"/>
  <SolidColorBrush x:Key="WouSurface" Color="#FF1A1F24"/>
  <SolidColorBrush x:Key="WouSurfaceAlt" Color="#FF20262D"/>
  <SolidColorBrush x:Key="WouBorder" Color="#FF303841"/>
  <SolidColorBrush x:Key="WouTextPrimary" Color="#FFF3F4F6"/>
  <SolidColorBrush x:Key="WouTextSecondary" Color="#FFAAB2BD"/>
  <SolidColorBrush x:Key="WouAccent" Color="#FF60A5FA"/>
  <SolidColorBrush x:Key="WouSuccess" Color="#FF34D399"/>
  <SolidColorBrush x:Key="WouWarning" Color="#FFFBBF24"/>
  <SolidColorBrush x:Key="WouError" Color="#FFF87171"/>
  <SolidColorBrush x:Key="WouButtonBackground" Color="#FF20262D"/>
  <SolidColorBrush x:Key="WouButtonHover" Color="#FF2A323B"/>
  <SolidColorBrush x:Key="WouButtonPressed" Color="#FF343D47"/>
  <SolidColorBrush x:Key="WouButtonDisabled" Color="#FF1A1F24"/>
  <Color x:Key="WouCardShadowColor">#FF000000</Color>
</ResourceDictionary>
'@

# TASK 1.1 RC5 GUI REPAIR (fix reale: dialog secondari illeggibili in
# dark mode - Maintenance/Software/OneDrive avevano il Background della
# finestra tematizzato, ma NESSUN controllo interno - TextBlock/Button/
# TextBox usavano il default di sistema o colori hardcoded, mai
# DynamicResource). Stili IMPLICITI (senza x:Key - TargetType da solo)
# si applicano AUTOMATICAMENTE a ogni controllo che non dichiara un
# proprio Style esplicito, senza dover toccare ogni singolo <Button>/
# <TextBox> nei 4 XAML dei dialog - stesso pattern applicato UNA SOLA
# VOLTA, mai un fix per singolo dialog. Un elemento con Foreground/Style
# esplicito (come i TextBlock della Home, che dichiarano gia' il
# proprio Foreground) non viene toccato (una proprieta' impostata
# direttamente ha sempre priorita' su uno stile implicito).
$Script:WOU_COMPONENT_STYLES_XAML = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <Style TargetType="Button">
    <Setter Property="Height" Value="30"/>
    <Setter Property="Padding" Value="10,0"/>
    <Setter Property="Background" Value="{DynamicResource WouButtonBackground}"/>
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
    <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
    <Setter Property="BorderThickness" Value="1"/>
    <Setter Property="FontSize" Value="12"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="ButtonBorder" Background="{TemplateBinding Background}"
                  BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"
                  CornerRadius="6" SnapsToDevicePixels="True">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                               Margin="{TemplateBinding Padding}" RecognizesAccessKey="True"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True">
              <Setter TargetName="ButtonBorder" Property="Background" Value="{DynamicResource WouButtonHover}"/>
              <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{DynamicResource WouAccent}"/>
            </Trigger>
            <Trigger Property="IsPressed" Value="True">
              <Setter TargetName="ButtonBorder" Property="Background" Value="{DynamicResource WouButtonPressed}"/>
            </Trigger>
            <Trigger Property="IsFocused" Value="True">
              <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{DynamicResource WouAccent}"/>
              <Setter TargetName="ButtonBorder" Property="BorderThickness" Value="2"/>
            </Trigger>
            <Trigger Property="IsEnabled" Value="False">
              <Setter TargetName="ButtonBorder" Property="Background" Value="{DynamicResource WouButtonDisabled}"/>
              <Setter TargetName="ButtonBorder" Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
              <Setter Property="Foreground" Value="{DynamicResource WouTextSecondary}"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="TextBlock">
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
  </Style>
  <Style TargetType="Label">
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
  </Style>
  <Style TargetType="CheckBox">
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
  </Style>
  <Style TargetType="TextBox">
    <Setter Property="Background" Value="{DynamicResource WouSurfaceAlt}"/>
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
    <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
    <Setter Property="CaretBrush" Value="{DynamicResource WouTextPrimary}"/>
    <Setter Property="SelectionBrush" Value="{DynamicResource WouAccent}"/>
  </Style>
  <Style TargetType="ListBox">
    <Setter Property="Background" Value="{DynamicResource WouSurfaceAlt}"/>
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
    <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
  </Style>
  <Style TargetType="ListView">
    <Setter Property="Background" Value="{DynamicResource WouSurfaceAlt}"/>
    <Setter Property="Foreground" Value="{DynamicResource WouTextPrimary}"/>
    <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
  </Style>
  <Style TargetType="ScrollViewer">
    <Setter Property="Background" Value="Transparent"/>
  </Style>
  <Style TargetType="Border" x:Key="WouDialogOutputBoxStyle">
    <Setter Property="Background" Value="{DynamicResource WouSurfaceAlt}"/>
    <Setter Property="BorderBrush" Value="{DynamicResource WouBorder}"/>
  </Style>
</ResourceDictionary>
'@

function Set-WouThemeResources {
    <# Applica la palette risolta (Light/Dark) PIU' gli stili condivisi
       dei componenti (implicit styles - Button/TextBlock/TextBox/ecc,
       TASK 1.1 RC5 GUI REPAIR) alle risorse della finestra - MERGE, mai
       una sostituzione totale (preserva gli stili CardStyle/
       CardButtonStyle/ecc gia' definiti nello XAML principale, che
       referenziano queste risorse tramite DynamicResource). L'ordine
       importa: la palette PRIMA (i colori), gli stili componenti DOPO
       (che li referenziano). #>
    param([Parameter(Mandatory = $true)][string]$Theme)
    $xamlText = if ($Theme -eq 'Dark') { $Script:WOU_DARK_PALETTE_XAML } else { $Script:WOU_LIGHT_PALETTE_XAML }
    $paletteReader = New-Object System.Xml.XmlNodeReader ([xml]$xamlText)
    $paletteDict = [Windows.Markup.XamlReader]::Load($paletteReader)
    $stylesReader = New-Object System.Xml.XmlNodeReader ([xml]$Script:WOU_COMPONENT_STYLES_XAML)
    $stylesDict = [Windows.Markup.XamlReader]::Load($stylesReader)
    $window.Resources.MergedDictionaries.Clear()
    $window.Resources.MergedDictionaries.Add($paletteDict)
    $window.Resources.MergedDictionaries.Add($stylesDict)
}

$Script:WOU_CURRENT_THEME = Get-WouWindowsThemePreference
Set-WouThemeResources -Theme $Script:WOU_CURRENT_THEME

# TASK 1.1 ULTIMO PASS UI (requisito esplicito, dopo evidenza reale): la
# massimizzazione incondizionata (turno precedente) copriva il clipping
# ma occupava tutto lo schermo anche quando non necessario. La finestra
# ora si apre alla dimensione REALMENTE necessaria per il layout (mai
# fullscreen di default), poi limitata alla WorkArea reale se lo schermo
# e' piu' piccolo - lo ScrollViewer della Home resta comunque la vera
# garanzia contro il clipping in quel caso (Section 8 del documento).
$window.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterScreen
$window.ResizeMode = [System.Windows.ResizeMode]::CanResize
$window.WindowState = [System.Windows.WindowState]::Normal

# DesiredWidth/DesiredHeight: si tenta di misurare la dimensione REALE
# richiesta dal contenuto (Window.Measure con vincoli infiniti, tecnica
# WPF standard) - se il risultato non e' plausibile (es. 0 o valori
# fuori scala, possibile su Windows PowerShell 5.1/WPF in certi
# contesti non riproducibili in questo ambiente di sviluppo), fallback
# a valori calibrati sul layout REALE di questa Home: due colonne di
# card da ~320 DIP piu' la colonna dettagli fissa a 360 DIP in
# larghezza; quattro righe di card (la piu' alta, Browser con
# Edge+Firefox affiancati, ~280 DIP) piu' titolo/stato in altezza.
# TASK 1.1 RC5 (fix reale dopo evidenza Windows reale): 920 lasciava
# OneDrive/History (ultima riga) tagliate sul fondo - aumentato il
# fallback e il fattore di clamp sulla WorkArea (0.95 -> 0.97), in
# entrambi i casi un margine modesto, coerente con quanto osservato
# (serviva "solo un po' piu' grande", non un salto drastico).
$desiredWidth = 1320
$desiredHeight = 1060
try {
    $window.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
    if ($window.DesiredSize.Width -gt 400 -and $window.DesiredSize.Width -lt 3000) { $desiredWidth = $window.DesiredSize.Width }
    if ($window.DesiredSize.Height -gt 300 -and $window.DesiredSize.Height -lt 3000) { $desiredHeight = $window.DesiredSize.Height }
} catch { }

try {
    $workArea = [System.Windows.SystemParameters]::WorkArea
    if ($workArea.Width -gt 0 -and $workArea.Height -gt 0) {
        $window.Width = [Math]::Min($desiredWidth, $workArea.Width * 0.97)
        $window.Height = [Math]::Min($desiredHeight, $workArea.Height * 0.97)
    } else {
        $window.Width = $desiredWidth
        $window.Height = $desiredHeight
    }
} catch {
    $window.Width = $desiredWidth
    $window.Height = $desiredHeight
}

$statusText   = $window.FindName('StatusText')
$hardwareText = $window.FindName('HardwareText')
$progressText = $window.FindName('ProgressText')
$outputBox    = $window.FindName('OutputBox')
$currentOutputText = $window.FindName('CurrentOutputText')
$btnShowDetails = $window.FindName('BtnShowDetails')

function Update-WouCurrentOutput {
    <#
      TASK 1.1 ULTIMO PASS UI (requisito esplicito): "Cosa ho fatto"
      mostra SEMPRE e SOLO il risultato dell'ULTIMA azione eseguita -
      mai una cronologia (quella e' il pulsante "Cronologia" dedicato,
      che riusa lo stesso meccanismo di History gia' esistente). SEMPRE
      replace, MAI prepend - mai un output stale lasciato sopra un
      risultato piu' recente. Chiamata centralmente da Write-WouOutput/
      Write-WouDialogOutput (mai da ogni singolo chiamante sparso nel
      codice) - qualunque azione (Apply/Revert/Install/Uninstall,
      incluse quelle read-only come Firefox STATUS/Quick Check/Full
      Audit) aggiorna automaticamente questa area.
    #>
    param([string]$Text)
    try { $currentOutputText.Text = $Text } catch { }
}


$btnShowDetails.Add_Click({
    if ($outputBox.Visibility -eq [System.Windows.Visibility]::Visible) {
        $outputBox.Visibility = [System.Windows.Visibility]::Collapsed
        $btnShowDetails.Content = "Mostra dettagli"
    } else {
        $outputBox.Visibility = [System.Windows.Visibility]::Visible
        $btnShowDetails.Content = "Nascondi dettagli"
    }
})



function Update-WouStatus {
    $stateRead = Get-WinOptState -Path $Script:WOU_STATE_PATH
    $profile = if ($stateRead.Status -eq 'Valid' -and $stateRead.State.CurrentProfile) { $stateRead.State.CurrentProfile } else { '(non impostato)' }
    # TASK 20G: mostra anche ProfileConsistency (gia' nello StateStore dal
    # TASK 7, MAI una nuova semantica introdotta qui) - dopo un Partial,
    # CurrentProfile resta correttamente quello precedente finche' il
    # nuovo profilo non e' completamente verificato (nessuna modifica a
    # questa logica, gia' garantita da Core).
    $consistency = if ($stateRead.Status -eq 'Valid' -and $stateRead.State.ProfileConsistency) { $stateRead.State.ProfileConsistency } else { '(sconosciuta)' }
    $pending = @(Get-WouPendingActions -Root $Script:WOU_PENDING_ROOT)
    $statusText.Text = "Profilo: $profile   |   ProfileConsistency: $consistency   |   Pending: $($pending.Count)"
}

function Update-WouHardwareSummary {
    <#
      BUG TROVATO IN TEST (Windows reale, GUI avviata dal vero entry
      point): Core\HardwareDetect.ps1 (TASK 20) veniva dot-sorgente ma
      MAI richiamato da nessun handler della GUI, e non esisteva alcun
      controllo XAML dedicato a mostrarlo - la sezione hardware era
      semplicemente assente, non un errore silenzioso. Questa funzione e
      il controllo HardwareText sopra sono la correzione minima.

      Eseguita nello stesso Runspace asincrono gia' usato altrove in
      questo file (Invoke-WouGuiActionAsync) - HardwareDetect interroga
      Get-PhysicalDisk/CIM, che su alcune macchine puo' non essere
      istantaneo: nessun motivo di introdurre un secondo pattern di
      esecuzione solo per questa sezione.
    #>
    Invoke-WouGuiActionAsync -Label 'HardwareDetect' -RequiredScripts @('Core\HardwareDetect.ps1') -ScriptBlock {
        $report = Get-WouHardwareDetectReport
        return $report
    } -OnComplete {
        param($Report)
        if ($null -eq $Report) { $hardwareText.Text = 'HardwareDetect: non disponibile'; return }
        $warnCount = @($Report.Warnings).Count
        $suffix = if ($warnCount -gt 0) { " ($warnCount avviso/i)" } else { '' }
        $hardwareText.Text = "HardwareDetect: consigliato $($Report.RecommendedProfile)$suffix"
        $Script:WOU_LAST_HARDWARE_REPORT = $Report
    }
}

function Format-WouFindingDetail {
    <#
      TASK 3.1.5 fix - bug reale verificato su Windows reale: Quick
      Check mostrava "Warning EventLog - 1 evento Critical nel log
      System nelle ultime 24 ore" ma per sapere QUALE evento fosse
      serviva PowerShell manuale - i dati (Evidence.SampleMessages)
      erano gia' raccolti dal collector, solo mai esposti in un formato
      leggibile.

      Riconosce la struttura Evidence.SampleMessages (prodotta da
      Collect-WouEventLogQuick, Diagnostics\Collectors.ps1) e produce un
      formato tabellare TimeCreated | LogName | ProviderName | EventId |
      Level, limitato ai primi 5 eventi campione (gia' limitati a monte
      dal collector, mai migliaia di eventi). Per ogni altro Finding
      senza questa struttura, nessun dettaglio extra oltre Severity/
      Title/Summary - mai un JSON generico illeggibile mostrato
      all'utente. Riusata da Quick Check, Full Audit e dal refresh
      diagnosi di Maintenance - una sola implementazione, mai duplicata
      per ciascun chiamante.
    #>
    param($Finding, $Recommendations = @())

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("[$($Finding.Severity)] $($Finding.Title): $($Finding.Summary)")

    if ($Finding.PSObject.Properties.Name -contains 'Evidence' -and $null -ne $Finding.Evidence) {
        if ($Finding.Evidence.PSObject.Properties.Name -contains 'SampleMessages' -and @($Finding.Evidence.SampleMessages).Count -gt 0) {
            foreach ($evt in @($Finding.Evidence.SampleMessages | Select-Object -First 5)) {
                $lines.Add("    $($evt.TimeCreated) | $($evt.LogName) | $($evt.ProviderName) | EventId=$($evt.Id) | Level=$($evt.Level)")
            }
        } else {
            # Fallback generico (comportamento gia' presente prima del
            # TASK 3.1.5) per qualunque Evidence senza la struttura
            # SampleMessages - mai perso il dato solo perche' non e' un
            # evento di log.
            $lines.Add("    Evidence: $($Finding.Evidence | ConvertTo-Json -Compress -Depth 5)")
        }
    }
    if ($Finding.PSObject.Properties.Name -contains 'RecommendationId' -and $Finding.RecommendationId -and $Recommendations) {
        $rec = @($Recommendations) | Where-Object { $_.Id -eq $Finding.RecommendationId } | Select-Object -First 1
        if ($rec) { $lines.Add("    Raccomandazione: $($rec.Title)") }
    }
    return ($lines -join "`r`n")
}


function Write-WouOutput {
    <# Scrive nel log tecnico (OutputBox, prepend, collassato di
       default) E aggiorna "Cosa ho fatto" con l'ultima azione (replace
       - TASK 1.1 ULTIMO PASS UI, requisito esplicito: "Cosa ho fatto"
       mostra SEMPRE e SOLO il risultato dell'azione piu' recente,
       qualunque essa sia - centralizzato qui una volta sola, invece di
       toccare ogni singolo chiamante sparso nel codice). #>
    param([string]$Text)
    $window.Dispatcher.Invoke([action]{
        $outputBox.Text = "$Text`r`n`r`n" + $outputBox.Text
    })
    try { Update-WouCurrentOutput -Text $Text } catch { }
}

$Script:WOU_ASYNC_STATES = @{}   # StateId (string) -> PSCustomObject di stato, vedi Invoke-WouGuiActionAsync

# TASK 1.1 SPRINT FINALE (fix reale refresh Software WPF) - STATE OBJECT
# ESPLICITO, mai catturato per riferimento di scope (stesso principio
# gia' validato e documentato per $Script:WOU_ASYNC_STATES/
# Invoke-WouAsyncTick): i controlli WPF del dialog Software (ListPanel/
# DlgProgress/DialogWindow/OutputControl) vengono popolati QUI da
# Show-WouSoftwareDialog al momento della creazione, e letti da QUI da
# ogni refresh - MAI passati tramite una catena di .GetNewClosure() a
# piu' livelli (installOnComplete -> Invoke-WouSoftwareRefresh), che sul
# Windows reale ha mostrato $DialogWindow/$ListPanel risultare (null) in
# quel contesto specifico (root cause non riprodotta con certezza in
# ambiente di sviluppo senza WPF - questo fix rimuove la dipendenza dalla
# catena di scope invece di continuare a indagarla).
$Script:WOU_SOFTWARE_DIALOG_CONTEXT = $null


function Invoke-WouAsyncTick {
    <#
      ═══════════════════════════════════════════════════════════════════
      BUG REALE TROVATO IN TEST (Windows PowerShell 5.1, crash GUI reale):
      "Impossibile recuperare la variabile $asyncResult perche' non e'
      stata impostata."
      ═══════════════════════════════════════════════════════════════════
      Causa (verificata, non solo ipotizzata): $asyncResult/$ps/$runspace/
      $OnComplete/$Label/$startedAt erano variabili LOCALI di
      Invoke-WouGuiActionAsync, referenziate da uno scriptblock passato a
      "$timer.Add_Tick({...})" SENZA GetNewClosure(). Un handler di
      evento .NET (Add_Tick/Add_Click) puo' essere invocato MOLTO PIU'
      TARDI, quando la funzione che lo ha registrato e' gia' terminata e
      il suo scope locale non esiste piu' - a differenza di una chiamata
      sincrona annidata (dove lo scope del chiamante e' ancora "vivo"),
      qui non c'e' piu' nulla da risalire. Su PowerShell 7 questo puo'
      apparentemente "funzionare" per una maggiore tolleranza
      implementativa nella risoluzione delle variabili di evento; su
      Windows PowerShell 5.1 sotto StrictMode fallisce esplicitamente,
      esattamente come riportato.

      NOTA: questo NON e' lo stesso bug di GetNewClosure() gia' trovato
      altrove nel progetto (che congela le CHIAMATE AD ALTRE FUNZIONI
      fatte da uno scriptblock) - qui il problema e' l'accesso a
      VARIABILI LOCALI di una funzione il cui scope e' gia' stato
      distrutto. GetNewClosure() risolverebbe ANCHE questo caso
      specifico, ma il progetto preferisce evitarlo (storico di bug
      trovati) - la soluzione qui e' invece uno STATE OBJECT ESPLICITO,
      mai catturato per riferimento di scope: ogni chiamata asincrona
      riceve un StateId (GUID) univoco, incorporato come STRINGA
      LETTERALE nel testo di un nuovo scriptblock generato con
      "[scriptblock]::Create()" - il valore e' scritto nel codice
      generato stesso, non referenziato tramite catena di scope, quindi
      sopravvive senza problemi alla scomparsa dello scope originale
      (verificato empiricamente con un caso minimo isolato prima di
      applicare questo fix). Lo stato vero e proprio (PowerShell,
      AsyncResult, Runspace, OnComplete, Label, StartedAt, Timer) vive in
      $Script:WOU_ASYNC_STATES, una mappa a scope di SCRIPT (sempre
      accessibile, esattamente come $Script:WOU_ROOT/$Script:WOU_LOGS_ROOT
      gia' referenziati con successo dagli Add_Click esistenti in questo
      stesso file), indicizzata da StateId - non da riferimenti di
      variabile locale.

      Questa funzione e' l'UNICO punto che gestisce il completamento di
      un'operazione asincrona - try/finally garantisce che timer/
      PowerShell/Runspace vengano sempre fermati e liberati una sola
      volta, e che ProgressText/Update-WouStatus vengano sempre
      aggiornati, indipendentemente dall'esito. Nessuna eccezione qui
      dentro puo' mai propagarsi fino a ShowDialog - e' essa stessa
      dentro un try/catch totale.
    #>
    param([Parameter(Mandatory = $true)][string]$StateId)

    $state = $Script:WOU_ASYNC_STATES[$StateId]
    if (-not $state) { return }   # gia' gestito/rimosso - non deve mai ripetere il completamento

    if (-not $state.AsyncResult.IsCompleted) { return }

    # Rimuove SUBITO lo stato dalla mappa - garantisce che EndInvoke venga
    # chiamato una sola volta anche se il Tick dovesse rientrare.
    $Script:WOU_ASYNC_STATES.Remove($StateId)

    # OPTIMIZE_STEP_5_WORKER_COMPLETED (TASK 20E §2) - genericamente per
    # OGNI operazione async (Label incluso nel messaggio), non solo
    # Optimize: questa e' l'unica funzione di completamento condivisa da
    # tutte le azioni, il punto naturale per questo tracciamento.
    try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ASYNC_STEP_5_WORKER_COMPLETED Label=$($state.Label)" } catch { }

    try {
        $state.Timer.Stop()
    } catch { }

    # BUG REALE TROVATO IN TEST (Windows reale, TASK 21B-B seguito): se
    # -OnComplete stesso lanciava un'eccezione (es. per un valore
    # inatteso), il vecchio codice lo richiamava una SECONDA volta con
    # $null - un difetto strutturale che poteva causare comportamento
    # duplicato/confuso (History scritta due volte, messaggi doppi, ecc.)
    # e rendere piu' difficile diagnosticare un fallimento reale. Ora
    # distinto esplicitamente: "EndInvoke ha fallito" (OnComplete non e'
    # MAI stato chiamato, quindi chiamarlo una volta con $null e'
    # corretto) da "OnComplete stesso ha lanciato" (contenuto qui, MAI
    # richiamato una seconda volta).
    $endInvokeOutcome = $null
    try {
        $outcome = $state.PowerShell.EndInvoke($state.AsyncResult)
        $endInvokeOutcome = $outcome[0]
    } catch {
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "ASYNC_ENDINVOKE_EXCEPTION Label=$($state.Label): $($_.Exception.Message)" } catch { }
    }

    try {
        if ($null -eq $endInvokeOutcome) {
            # EndInvoke stesso ha fallito - OnComplete non e' MAI stato
            # chiamato finora, quindi UNA chiamata con $null e' corretta.
            if ($state.OnComplete) {
                & $state.OnComplete $null
            } else {
                Write-WouOutput -Text ("[$($state.Label)] Maintenance action failed: operazione non completata. [Mostra dettagli] -> log tecnico.")
            }
        } elseif ($endInvokeOutcome.Success) {
            if ($state.OnComplete) {
                & $state.OnComplete $endInvokeOutcome.Result
            } else {
                $durationMs = [int]((Get-Date) - $state.StartedAt).TotalMilliseconds
                $summaryText = ("[$($state.Label)] completata in ${durationMs}ms.`r`n$($endInvokeOutcome.Result)")
                Write-WouOutput -Text $summaryText
                try { Update-WouCurrentOutput -Text $summaryText } catch { }
            }
        } else {
            if ($state.OnComplete) {
                & $state.OnComplete $null
            } else {
                $friendly = ConvertTo-WouUserFriendlyError -ErrorRecord ([PSCustomObject]@{ Exception = [PSCustomObject]@{ Message = $endInvokeOutcome.Error }; ScriptStackTrace = '(runspace)' }) -LogsRoot $Script:WOU_LOGS_ROOT
                Write-WouOutput -Text ("[$($state.Label)] " + $friendly)
            }
        }
    } catch {
        # -OnComplete STESSO ha lanciato - contenuto qui, MAI una seconda
        # chiamata (il bug reale corretto in questo fix).
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "ASYNC_ONCOMPLETE_EXCEPTION Label=$($state.Label): $($_.Exception.Message)" } catch { }
        try { Write-WouOutput -Text ("[$($state.Label)] Maintenance action failed: la visualizzazione del risultato ha generato un errore. [Mostra dettagli] -> log tecnico.") } catch { }
    } finally {
        try { $state.PowerShell.Dispose() } catch { }
        try { $state.Runspace.Close() } catch { }
        try { $state.ProgressTextControl.Text = "" } catch { }
        try { Update-WouStatus } catch { }
    }
}


function Invoke-WouGuiActionAsync {
    <#
      Esegue $ScriptBlock in un Runspace separato (TASK 20 §20:
      responsiveness) - la finestra resta interattiva, "In corso..." viene
      mostrato, l'aggiornamento finale della UI avviene via Dispatcher
      (thread-safe, sempre sul thread UI perche' DispatcherTimer.Tick
      viene invocato dal Dispatcher della finestra). Qualunque eccezione
      viene tradotta in un messaggio user-facing (§19), mai un'eccezione
      grezza mostrata all'utente - vedi Invoke-WouAsyncTick per il
      completamento, dove vive tutta la gestione errori.

      ═══════════════════════════════════════════════════════════════════
      BUG REALE TROVATO IN TEST (Windows reale, dopo il fix TASK 20C):
      "HardwareDetect: non disponibile" - causa DIVERSA e piu' profonda di
      quanto ipotizzato inizialmente. Riprodotta empiricamente, non solo
      ipotizzata, con [powershell]::AddScript() su un Runspace separato
      (esattamente questo meccanismo):
        1. "$using:WOU_ROOT" NON e' supportato fuori da Invoke-Command/
           Start-Job/InlineScript - l'errore reale del motore e':
           "A Using variable cannot be retrieved..." Ogni singola azione
           async della GUI (non solo HardwareDetect) usava questo
           pattern, quindi erano probabilmente TUTTE silenziosamente
           compromesse.
        2. PIU' SOTTILE: anche dopo aver dot-sorgente correttamente i
           RequiredScripts DENTRO il worker (funzione confermata
           presente via Get-Command), invocare "& $Body" quando $Body e'
           uno [scriptblock] gia' COMPILATO nel runspace ORIGINARIO (UI)
           e poi passato come oggetto attraverso ".AddArgument()" fallisce
           COMUNQUE con "term not recognized" - lo scriptblock resta
           legato al contesto in cui e' stato creato. La soluzione
           verificata: convertire $ScriptBlock in TESTO
           ("$ScriptBlock.ToString()") e ricostruirlo con
           "[scriptblock]::Create($BodyText)" DENTRO il worker stesso -
           cosi' viene compilato/risolto nel runspace corretto.
      ═══════════════════════════════════════════════════════════════════

      -RequiredScripts (TASK 20D): elenco di percorsi relativi a WOU_ROOT
      da dot-sorgere DENTRO il worker PRIMA di eseguire $ScriptBlock - MAI
      piu' un dot-source scritto dentro lo script block stesso (che
      dipenderebbe da $using:, non supportato qui).

      -ContextVariables (TASK 20D): hashtable Nome->Valore, impostate come
      variabili LOCALI nel worker (visibili a $ScriptBlock tramite la
      normale risalita di scope di PowerShell per "& $body" invocato in
      modo sincrono nella stessa esecuzione - verificato empiricamente,
      diverso dal caso Add_Tick/TASK 20C che era invece un handler di
      evento DETACHED) - sostituisce ogni "$using:NomeVariabile" con la
      stessa variabile senza prefisso nel testo di $ScriptBlock.

      -OnComplete (TASK 20B/20C, invariato): se fornito, riceve il
      risultato GREZZO al posto della scrittura di default nell'OutputBox.
      Eseguito SEMPRE sul thread UI (mai attraverso il confine di
      runspace), quindi non soggetto a nessuno dei due problemi sopra.

      -ProgressTextControl (TASK 21B, opzionale): controllo di testo su
      cui mostrare "In corso: ..." - default $progressText (la finestra
      principale, comportamento ESATTAMENTE invariato per ogni chiamata
      esistente che non lo specifica). Introdotto per i dialog secondari
      (es. Software) che hanno un proprio indicatore di progresso -
      MAI un secondo meccanismo async parallelo, solo un target diverso
      per lo stesso identico meccanismo (RequiredScripts/ContextVariables/
      state map/timer/cleanup/error boundary tutti invariati).
    #>
    param(
        [scriptblock]$ScriptBlock,
        [string]$Label,
        [scriptblock]$OnComplete = $null,
        [string[]]$RequiredScripts = @(),
        [hashtable]$ContextVariables = @{},
        $ProgressTextControl = $progressText
    )

    $ProgressTextControl.Text = "In corso: $Label..."

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    $ps.AddScript({
        param($RootPath, $Scripts, $Vars, $BodyText)
        Set-Location $RootPath
        try {
            foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
            foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
            $body = [scriptblock]::Create($BodyText)
            $result = & $body
            return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
        } catch {
            return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
        }
    }).AddArgument($Script:WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()) | Out-Null

    $asyncResult = $ps.BeginInvoke()

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)

    $stateId = [guid]::NewGuid().ToString()
    $Script:WOU_ASYNC_STATES[$stateId] = [PSCustomObject]@{
        PowerShell  = $ps
        AsyncResult = $asyncResult
        Runspace    = $runspace
        OnComplete  = $OnComplete
        Label       = $Label
        StartedAt   = Get-Date
        Timer       = $timer
        ProgressTextControl = $ProgressTextControl
    }

    # StateId incorporato come STRINGA LETTERALE nel testo generato - MAI
    # una variabile catturata per riferimento di scope (vedi motivazione
    # completa in Invoke-WouAsyncTick). Il Tick puo' scattare molte volte
    # prima del completamento: Invoke-WouAsyncTick stessa verifica
    # IsCompleted e ritorna subito se non ancora pronta.
    $tickHandler = [scriptblock]::Create("Invoke-WouAsyncTick -StateId '$stateId'")
    $timer.Add_Tick($tickHandler)
    $timer.Start()
}


# ─────────────────────────────────────────────────────────────────────────────
# EVENT HANDLER - ognuno chiama SOLO funzioni backend gia' esistenti.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouOptimizePreview {
    <#
      TASK 20E §6: separata da Invoke-WouGuiOptimize per essere testabile
      in isolamento, SENZA WPF - costruisce SOLO il testo di anteprima/
      conferma, NESSUNA scrittura, NESSUNA esecuzione. HardwareDetect
      deve dare Recommended profile/Warnings PRIMA della conferma (TASK
      20 §5) - MAI bloccare la scelta esplicita dell'utente (HardwareDetect
      osserva, non decide). Usa l'ultimo report gia' calcolato all'avvio
      (Update-WouHardwareSummary) se disponibile, per non ricalcolarlo ad
      ogni click - la macchina non cambia nel corso della sessione GUI.
    #>
    param([Parameter(Mandatory = $true)][string]$TargetProfile)

    $hwNote = ''
    if ($Script:WOU_LAST_HARDWARE_REPORT) {
        $hw = $Script:WOU_LAST_HARDWARE_REPORT
        $hwNote = "`n`nHardwareDetect: profilo consigliato $($hw.RecommendedProfile)."
        foreach ($w in @($hw.Warnings)) { $hwNote += "`nAvviso: $w" }
    }
    # BUG REALE TROVATO IN TEST (Windows reale, TASK 20F): "?" e' un
    # carattere VALIDO in un nome di variabile PowerShell - dentro una
    # stringa interpolata, "$TargetProfile?" veniva quindi analizzato come
    # riferimento a una variabile letteralmente chiamata "TargetProfile?"
    # (mai impostata), non come "$TargetProfile" seguito dal carattere "?"
    # di testo. Errore reale riprodotto: "Impossibile recuperare la
    # variabile $TargetProfile? perche' non e' stata impostata." Fix: "-f"
    # elimina l'ambiguita' alla radice (nessuna interpolazione diretta
    # seguita da punteggiatura che potrebbe far parte di un nome di
    # variabile).
    return ('Applicare il profilo {0}? Verra'' mostrato il risultato al termine.{1}' -f $TargetProfile, $hwNote)
}


function Invoke-WouGuiOptimize {
    <#
      ═══════════════════════════════════════════════════════════════════
      BUG REALE TROVATO IN TEST (Windows reale, TASK 20E): premendo
      "Optimize: BALANCED" la GUI si chiudeva completamente - nessuna
      eccezione visibile, nessun messaggio, la finestra spariva del
      tutto. Causa precisa non isolabile senza esecuzione WPF reale (non
      disponibile in questo ambiente di sviluppo) - MA il principio
      richiesto e' incondizionato: "un errore Optimize non deve mai
      chiudere la GUI", indipendentemente da QUALE riga specifica lanci.
      Con "$ErrorActionPreference = 'Stop'" impostato globalmente in
      questo file, QUALUNQUE eccezione non gestita in un Add_Click (un
      event handler WPF) puo' propagarsi fino a terminare l'intero
      processo - a differenza degli altri pulsanti (es. Quick Check), che
      non hanno lavoro sincrono significativo PRIMA di
      Invoke-WouGuiActionAsync, Optimize costruiva l'anteprima e mostrava
      un MessageBox PRIMA del worker: qualunque eccezione in quella fase
      sincrona (mai contenuta finora) poteva propagarsi senza controllo.
      Fix: containment ESPLICITO e INCONDIZIONATO dell'intera funzione,
      piu' tracciamento a step su Logs\ (mai la sola console, che
      WinOpt.cmd puo' nascondere) per identificare in futuro l'esatto
      punto di un eventuale nuovo fallimento.
      ═══════════════════════════════════════════════════════════════════
    #>
    param([string]$TargetProfile)

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "OPTIMIZE_STEP_1_HANDLER_ENTER TargetProfile=$TargetProfile"

    try {
        $previewText = Get-WouOptimizePreview -TargetProfile $TargetProfile
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "OPTIMIZE_STEP_2_HARDWARE_READY"

        $confirm = [System.Windows.MessageBox]::Show($previewText, "Conferma", 'YesNo', 'Question')
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "OPTIMIZE_STEP_3_CONFIRMATION_READY Result=$confirm"
        if ($confirm -ne 'Yes') { return }

        Invoke-WouGuiActionAsync -Label "Optimize $TargetProfile" `
            -RequiredScripts @(
                'Core\StateStore.ps1', 'Core\AdoptionStore.ps1', 'Core\RestoreEngine.ps1', 'Core\VerifyEngine.ps1',
                'Core\PolicyEngine.ps1', 'Core\PlanExecutor.ps1', 'Core\ProfileTransitionOrchestrator.ps1',
                'Core\DomainAdoptionWorkflow.ps1', 'Core\ProfileDomainRegistry.ps1', 'State\ActionHistory.ps1'
            ) `
            -ContextVariables @{
                WOU_STATE_PATH    = $Script:WOU_STATE_PATH
                WOU_ADOPTION_ROOT = $Script:WOU_ADOPTION_ROOT
                WOU_HISTORY_ROOT  = $Script:WOU_HISTORY_ROOT
                TargetProfile     = $TargetProfile
            } `
            -ScriptBlock {
            # Core\ProfileDomainRegistry.ps1 (in RequiredScripts) dot-sorge
            # a sua volta i 6 file Domains\*.ps1 tramite $PSScriptRoot
            # relativo alla propria posizione (Core\) - verificato leggendo
            # il codice reale di ProfileDomainRegistry.ps1 E di ciascuno
            # dei 6 domini (ognuno dot-sorge a propria volta
            # WindowsBaselineDomain.ps1 per le primitive condivise, sempre
            # via $PSScriptRoot) - risolve correttamente indipendentemente
            # dal runspace, nessun dot-source ridondante qui. Verificato
            # anche con un test eseguibile reale (Test-Integration.ps1).
            #
            # TASK 20G: ritorna l'oggetto STRUTTURATO REALE gia' prodotto
            # da Invoke-WouProfileTransition (mai un riassunto testuale
            # costruito qui) - la formattazione/il logging dettagliato
            # avvengono in -OnComplete, sul thread UI, dove Write-WouLog e'
            # nativamente disponibile. TargetProfile e' sempre incluso
            # nell'oggetto ritornato: -OnComplete non deve MAI referenziare
            # $TargetProfile (variabile locale di Invoke-WouGuiOptimize) -
            # verificato empiricamente che una variabile locale della
            # funzione che definisce -OnComplete NON e' accessibile quando
            # -OnComplete viene invocato piu' tardi (stesso bug del TASK
            # 20C, stesso principio: mai una variabile locale referenziata
            # da un callback detached).
            $adoptions = Invoke-WouEnsureAllProfileDomainsAdopted -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT
            $failed = @($adoptions | Where-Object { $_.Result -ne 'Adopted' })
            if ($failed.Count -gt 0) {
                return [PSCustomObject]@{ Kind = 'AdoptionFailed'; TargetProfile = $TargetProfile; Message = "Adozione fallita per: $(($failed | ForEach-Object { $_.DisplayName }) -join ', ')" }
            }

            $stateNow = (Get-WinOptState -Path $WOU_STATE_PATH).State
            if (-not $stateNow.CurrentProfile) { $stateNow.CurrentProfile = 'PERFORMANCE'; Save-WinOptState -Path $WOU_STATE_PATH -StateObject $stateNow | Out-Null }

            $specs = Get-WouProfileDomainSpecs
            $result = Invoke-WouProfileTransition -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT `
                -TargetProfile $TargetProfile -DomainSpecs $specs -KnownProfiles @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')

            if ($result.TransitionOutcome -eq 'Blocked') {
                return [PSCustomObject]@{ Kind = 'Blocked'; TargetProfile = $TargetProfile; Message = "Bloccato: $($result.Reason)" }
            }
            Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'ProfileTransition' -SourceProfile $result.SourceProfile -TargetProfile $result.TargetProfile -Action 'GUI-Optimize' -Outcome $result.PlanOutcome) | Out-Null

            return [PSCustomObject]@{
                Kind          = 'TransitionResult'
                SourceProfile = $result.SourceProfile
                TargetProfile = $result.TargetProfile
                PlanOutcome   = $result.PlanOutcome
                Rows          = $result.Rows
            }
        } -OnComplete {
            param($OptResult)
            # ═══════════════════════════════════════════════════════════
            # TASK 20G: Windows reale ha mostrato PlanOutcome=Partial con
            # [NoOp=109, Restored=3, WriteFailed=1] - ma nessun dettaglio
            # su QUALE proprieta' fosse WriteFailed. Lo schema reale delle
            # righe (Domain/Property/PlannedAction/ExecutionOutcome/
            # PreviousValue/TargetValue/ActualValue/Reason) e' quello gia'
            # prodotto da Invoke-WouPlanRow (Core\PlanExecutor.ps1) - MAI
            # inventato qui. La lista di outcome "di fallimento" e' quella
            # GIA' definita da Core stesso
            # ($Script:WOU_TRANSITION_FAILURE_OUTCOMES in
            # ProfileTransitionOrchestrator.ps1) + 'Blocked' - riusata
            # identica, non reinventata. NotApplicable resta
            # esplicitamente escluso (mai trattato come errore).
            # ═══════════════════════════════════════════════════════════
            if ($null -eq $OptResult) {
                Write-WouOutput -Text "[Optimize] Operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }

            switch ($OptResult.Kind) {
                'AdoptionFailed' { Write-WouOutput -Text "[Optimize $($OptResult.TargetProfile)] $($OptResult.Message)"; return }
                'Blocked'        { Write-WouOutput -Text "[Optimize $($OptResult.TargetProfile)] $($OptResult.Message)"; return }
                'TransitionResult' {
                    $rows = @($OptResult.Rows)
                    $byOutcome = ($rows | Group-Object ExecutionOutcome | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ', '
                    $lines = New-Object System.Collections.Generic.List[string]
                    $lines.Add("$($OptResult.SourceProfile) -> $($OptResult.TargetProfile): PlanOutcome=$($OptResult.PlanOutcome) [$byOutcome]")

                    # TASK 3.1.4 fix - bug reale verificato su Windows
                    # reale: il riepilogo mostrava "NoOp 32 / Applied 81 /
                    # Restored 4" ma non permetteva di sapere QUALI fossero
                    # le proprieta' Restored - solo le righe FAILED avevano
                    # un dettaglio. "Restored" e' un esito distinto da
                    # Applied (una proprieta' e' stata ripristinata al
                    # valore di Adoption durante la transizione, non solo
                    # scritta al nuovo target) e merita la stessa
                    # visibilita' di un fallimento per il debug LIVE.
                    # NoOp/Applied non compaiono qui in dettaglio (volume
                    # tipicamente troppo alto per un blocco testuale
                    # leggibile - restano nel conteggio aggregato sopra) -
                    # il LOG TECNICO invece riporta OGNI riga, qualunque
                    # l'esito (vedi sotto), soddisfacendo il requisito "il
                    # log deve contenere il dettaglio completo".
                    $failureOutcomes = @('WriteFailed', 'VerifyMismatch', 'VerifyUnknown', 'PreconditionFailed', 'Blocked')
                    $failingRows = @($rows | Where-Object { $failureOutcomes -contains $_.ExecutionOutcome })
                    $restoredRows = @($rows | Where-Object { $_.ExecutionOutcome -eq 'Restored' })

                    foreach ($row in $failingRows) {
                        $lines.Add("FAILED:")
                        $lines.Add("  Domain: $($row.Domain)")
                        $lines.Add("  Property: $($row.Property)")
                        $lines.Add("  Action: $($row.PlannedAction)")
                        $lines.Add("  Outcome: $($row.ExecutionOutcome)")
                        $lines.Add("  Error: $($row.Reason)")
                        $lines.Add("  PreviousValue: $($row.PreviousValue)   TargetValue: $($row.TargetValue)   ActualValue: $($row.ActualValue)")
                    }
                    foreach ($row in $restoredRows) {
                        $lines.Add("RESTORED:")
                        $lines.Add("  Domain: $($row.Domain)")
                        $lines.Add("  Property: $($row.Property)")
                        $lines.Add("  Action: $($row.PlannedAction)")
                        $lines.Add("  PreviousValue: $($row.PreviousValue)   TargetValue: $($row.TargetValue)   ActualValue: $($row.ActualValue)")
                    }

                    # Log tecnico: OGNI riga, qualunque l'esito - non solo
                    # le fallite. Livello ERROR solo per un fallimento
                    # vero, INFO per tutto il resto (NoOp/Applied/
                    # Restored/NotApplicable inclusi).
                    foreach ($row in $rows) {
                        $logLevel = if ($failureOutcomes -contains $row.ExecutionOutcome) { 'ERROR' } else { 'INFO' }
                        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level $logLevel -Message (
                            "PROFILE_ROW_DETAIL SourceProfile={0} TargetProfile={1} Domain={2} Property={3} Action={4} Outcome={5} ErrorMessage={6} PreviousValue={7} TargetValue={8} ActualValue={9}" `
                                -f $OptResult.SourceProfile, $OptResult.TargetProfile, $row.Domain, $row.Property, $row.PlannedAction, $row.ExecutionOutcome, $row.Reason, $row.PreviousValue, $row.TargetValue, $row.ActualValue
                        )
                    }

                    Write-WouOutput -Text ($lines -join "`r`n")
                }
                default { Write-WouOutput -Text "[Optimize] Risultato non riconosciuto - vedi log tecnico." }
            }
        }

        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "OPTIMIZE_STEP_4_WORKER_STARTED"
    } catch {
        # Containment INCONDIZIONATO (TASK 20E §3): qualunque eccezione in
        # QUALUNQUE punto della funzione - mai propagata, mai chiude la
        # finestra. OPTIMIZE_STEP_5_WORKER_COMPLETED viene invece loggato
        # genericamente da Invoke-WouAsyncTick per OGNI operazione async
        # (Label incluso), Optimize compreso.
        $friendly = ConvertTo-WouUserFriendlyError -ErrorRecord $_ -LogsRoot $Script:WOU_LOGS_ROOT
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "OPTIMIZE_HANDLER_EXCEPTION TargetProfile=$TargetProfile : $($_.Exception.Message)"
        Write-WouOutput -Text "[Optimize $TargetProfile] $friendly"
        $progressText.Text = ""
    }
}


function Write-WouDialogOutput {
    <#
      TASK 21B-B: helper condiviso per scrivere nell'OutputBox di un
      dialog secondario - DEFINITA A LIVELLO TOP-LEVEL (mai nidificata
      dentro un dialog specifico), stesso "piano" di Invoke-WouGuiActionAsync
      e Write-WouOutput, gia' verificate risolvibili correttamente
      attraverso .GetNewClosure() e da callback detached (Invoke-WouAsyncTick)
      in tutto il resto del file.

      $DialogWindow/$OutputControl sono passati esplicitamente come
      parametri (mai catturati implicitamente) - una FUNZIONE nidificata
      dentro un dialog specifico NON e' risolvibile in modo affidabile da
      uno scriptblock passato attraverso .GetNewClosure() (bug reale
      trovato in test, Windows reale, TASK 21B-B - vedi cronologia
      completa in Show-WouMaintenanceDialog) - le VARIABILI catturate per
      valore restano invece affidabili, quindi passarle come argomenti a
      una funzione top-level e' il fix corretto, non un workaround
      arbitrario.
    #>
    param($DialogWindow, $OutputControl, [string]$Text)
    try {
        $DialogWindow.Dispatcher.Invoke([action]{
            $OutputControl.Text = "$Text`r`n`r`n" + $OutputControl.Text
            # TASK 3.1.3 micro-fix - bug reale verificato su Windows
            # reale: il testo veniva scritto ma non risultava visibile
            # nel dialog Maintenance - stesso identico problema gia'
            # risolto per la lista Software (UpdateLayout esplicito
            # dopo modifiche multiple/rapide al controllo, invece di
            # affidarsi al prossimo ciclo naturale di rendering).
            try { $OutputControl.UpdateLayout() } catch { }
        })
        try { Update-WouCurrentOutput -Text $Text } catch { }
    } catch {
        # BUG REALE TROVATO SU WINDOWS ("Impossibile trovare la proprieta'
        # 'Dispatcher' in questo oggetto"): in certi contesti annidati
        # (refresh Software richiamato DA DENTRO l'-OnComplete di
        # installazione/rimozione, gia' esso stesso in esecuzione sul
        # thread Dispatcher tramite Invoke-WouAsyncTick), $DialogWindow
        # puo' non essere il vero oggetto Window WPF atteso. Diagnostica
        # esplicita del tipo runtime (richiesta per isolare la causa
        # precisa), poi fallback SICURO: scrittura diretta su
        # $OutputControl - siamo comunque gia' sul thread UI in questo
        # punto (Write-WouDialogOutput viene sempre chiamata da dentro un
        # -OnComplete, eseguito da Invoke-WouAsyncTick sul Dispatcher) -
        # mai un crash totale del refresh per questo.
        try {
            $typeName = if ($null -eq $DialogWindow) { '(null)' } else { $DialogWindow.GetType().FullName }
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "SOFTWARE_REFRESH_TARGET_TYPE=$typeName DispatcherInvokeError=$($_.Exception.Message)"
        } catch { }
        try { $OutputControl.Text = "$Text`r`n`r`n" + $OutputControl.Text; $OutputControl.UpdateLayout() } catch { }
        try { Update-WouCurrentOutput -Text $Text } catch { }
    }
}


function Get-WouCurrentMaintenanceDiag {
    <#
      TASK 21B-B (fix successivo): bug reale trovato in test - una
      lettura DIRETTA di una variabile $Script: dentro uno scriptblock
      passato attraverso .GetNewClosure() NON lancia un'eccezione, ma
      restituisce uno SNAPSHOT OBSOLETO (verificato empiricamente con un
      caso minimo isolato: il valore letto era quello precedente
      all'ultimo aggiornamento, non quello corrente) - diverso e piu'
      subdolo del problema di risoluzione delle funzioni nidificate gia'
      corretto in precedenza. Il fix e' lo stesso principio: passare
      SEMPRE attraverso una funzione TOP-LEVEL (mai un accesso diretto a
      $Script: dentro una closure) - le chiamate a funzioni top-level
      sono gia' verificate affidabili in questo stesso contesto.
    #>
    return $Script:__WouMaintenanceDiag
}


function Invoke-WouMaintenanceButtonClick {
    <#
      TASK 21B-B (fix root-cause definitivo) - il log tecnico reale su
      Windows mostrava che il fallimento avveniva PRIMA di
      MAINT_BEFORE_CONFIRM (il MessageBox stesso non compariva mai) -
      quindi prima ancora dell'ingresso nelle prime istruzioni del click
      handler. L'UNICA differenza strutturale fra i pulsanti Maintenance
      (falliti) e OGNI ALTRO pulsante di questo file (tutti funzionanti,
      confermato su Windows reale) era: (a) creati DINAMICAMENTE (non da
      XAML/FindName), (b) .Add_Click() riceveva uno scriptblock passato
      attraverso ".GetNewClosure()" - combinazione MAI usata altrove in
      questo file e MAI verificabile in modo conclusivo in questo
      ambiente (WPF non disponibile; anche un test con eventi .NET
      generici non ha dato risultati osservabili in modo affidabile qui).

      FIX: rimosso completamente ".GetNewClosure()" dal pulsante - usata
      invece la STESSA tecnica gia' validata su Windows reale per
      Invoke-WouAsyncTick (TASK 20C, DispatcherTimer.Tick, un altro
      evento WPF "detached"): il valore (qui, ActionId) viene incorporato
      come TESTO LETTERALE in uno scriptblock generato con
      "[scriptblock]::Create()" - scritto nel codice generato stesso,
      mai referenziato tramite catena di scope/closure. Questa funzione
      (TOP-LEVEL, mai nidificata) e' il bersaglio di quello scriptblock
      generato - riceve solo ActionId (stringa primitiva), rilegge
      l'ActionEntry completo dal catalogo (fonte di verita' gia'
      esistente, MAI un oggetto catturato per closure), e usa
      $Script:WOU_MAINT_DLG/$Script:WOU_MAINT_DLG_OUTPUT/
      $Script:WOU_MAINT_DLG_PROGRESS (scope SCRIPT, impostati una volta
      sola all'apertura del dialog) per i controlli del dialog - stesso
      identico pattern di $window/$outputBox/$progressText, gia'
      dimostrato affidabile da OGNI ALTRO pulsante di questo file.
    #>
    param([Parameter(Mandatory = $true)][string]$ActionId)

    try {
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_CLICK_ENTER ActionId=$ActionId"

        $entry = @(Get-WouMaintenanceActionCatalog) | Where-Object { $_.Id -eq $ActionId } | Select-Object -First 1
        if (-not $entry) {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "MAINT_CLICK_ERROR ActionId=$ActionId Error=ActionEntry non trovato nel catalogo"
            return
        }
        $diagNow = Get-WouCurrentMaintenanceDiag
        $justified = [bool]($diagNow -and (@(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $diagNow) | Where-Object { $_.ActionEntry.Id -eq $ActionId }))
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_CLICK_STATE ActionId=$ActionId Justified=$justified"

        $detailText = "$($entry.Title)`n`n$($entry.Description)`n`nRiskLevel: $($entry.RiskLevel)`nTimeClass: $($entry.TimeClass)`nRequiresReboot: $($entry.RequiresReboot)"
        if (-not $justified) { $detailText += "`n`nNessuna anomalia diagnostica attuale richiede questa operazione." }
        if ($entry.RiskLevel -in @('Medium', 'High')) { $detailText = "ATTENZIONE: RiskLevel=$($entry.RiskLevel)`n`n$detailText" }

        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_BEFORE_CONFIRM ActionId=$ActionId"
        $confirm = [System.Windows.MessageBox]::Show("$detailText`n`nProcedere?", "Conferma - $ActionId", 'YesNo', 'Question')
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_AFTER_CONFIRM Result=$confirm ActionId=$ActionId"
        if ($confirm -ne 'Yes') { return }

        Invoke-WouMaintenanceGuiAction -ActionId $ActionId -Justified $justified -DialogWindow $Script:WOU_MAINT_DLG -OutputControl $Script:WOU_MAINT_DLG_OUTPUT -ProgressTextControl $Script:WOU_MAINT_DLG_PROGRESS
    } catch {
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "MAINT_CLICK_ERROR ActionId=$ActionId Error=$($_.Exception.Message)" } catch { }
        try { Write-WouDialogOutput -DialogWindow $Script:WOU_MAINT_DLG -OutputControl $Script:WOU_MAINT_DLG_OUTPUT -Text "[$ActionId] Maintenance action failed: $($_.Exception.Message)" } catch { }
    }
}


function Invoke-WouMaintenanceGuiAction {
    <#
      TASK 21B-B (fix successivo) - ROOT CAUSE: il log tecnico reale su
      Windows mostrava "ASYNC_STEP_5_WORKER_COMPLETED" per HardwareDetect
      e per la diagnosi Maintenance, ma MAI per le singole action (SFC/
      DISM/CHKDSK/ReviewPendingReboot) - e nessun processo dism.exe/
      dismhost.exe compariva mai durante il test DISM. Questo dimostra
      che il fallimento avveniva PRIMA che il worker della SINGOLA action
      venisse anche solo avviato - dentro il click handler per-riga,
      pesantemente annidato in ".GetNewClosure()".

      FIX ARCHITETTURALE (non solo un altro patch difensivo): l'INTERA
      logica di sottomissione (costruzione RequiredScripts/
      ContextVariables, chiamata a Invoke-WouGuiActionAsync con
      -ScriptBlock/-OnComplete) e' ora in QUESTA funzione TOP-LEVEL,
      SEPARATA e TESTABILE - il click handler per-riga (dentro
      GetNewClosure()) diventa "sottilissimo": costruisce solo il testo
      di conferma, mostra il MessageBox, e se l'utente conferma chiama
      QUESTA funzione con argomenti gia' risolti (ActionId/Justified come
      valori primitivi, DialogWindow/OutputControl come riferimenti gia'
      verificati affidabili attraverso GetNewClosure()). Nessuna logica
      di Invoke-WouGuiActionAsync/costruzione ContextVariables resta piu'
      dentro la closure del pulsante - qualunque fosse la causa esatta
      del fallimento silenzioso (mai riprodotta con certezza nemmeno con
      test mirati), spostare la logica FUORI dalla closure elimina
      l'intera classe di rischio.

      Riceve DialogWindow/OutputControl espliciti (mai $dlg/$dlgOutput
      impliciti) - stessa disciplina di Write-WouDialogOutput, cosi'
      questa funzione e' anche chiamabile/testabile in isolamento, senza
      dover costruire un intero dialog.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ActionId,
        [bool]$Justified = $false,
        [Parameter(Mandatory = $true)]$DialogWindow,
        [Parameter(Mandatory = $true)]$OutputControl,
        $ProgressTextControl = $null
    )

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_BEFORE_ASYNC ActionId=$ActionId"

    # BUG TROVATO E CORRETTO IN QUESTO STESSO FIX (prima della consegna,
    # verificato empiricamente): -OnComplete, senza .GetNewClosure(), fa
    # riferimento a $DialogWindow/$OutputControl - PARAMETRI LOCALI di
    # QUESTA funzione - che pero' RITORNA prima che -OnComplete venga
    # invocato piu' tardi (via Invoke-WouAsyncTick). Riprodotto un
    # fallimento identico al TASK 20C originale con un caso minimo
    # isolato PRIMA di applicare questo fix: ".GetNewClosure()" applicato
    # ESPLICITAMENTE allo scriptblock -OnComplete (costruito qui come
    # variabile a parte, non piu' inline) risolve il problema - stesso
    # principio gia' verificato affidabile per i pulsanti Software/
    # Maintenance (cattura di VALORI locali, mai una funzione nidificata
    # o una lettura diretta di $Script:).
    $onCompleteBlock = {
        param($MaintResult)
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_ONCOMPLETE" } catch { }
        try {
            if ($null -eq $MaintResult) {
                Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Maintenance action failed: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }
            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add("Status=$($MaintResult.Status)  VerificationStatus=$($MaintResult.VerificationStatus)")
            if ($MaintResult.OutputSummary) { $lines.Add($MaintResult.OutputSummary) }
            if ($MaintResult.ErrorMessage) { $lines.Add("Errore: $($MaintResult.ErrorMessage)") }
            if ($MaintResult.RebootRequired) { $lines.Add(""); $lines.Add("RIAVVIO NECESSARIO per completare questa operazione - nessun riavvio e' stato eseguito automaticamente.") }
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "MAINT_ONERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Maintenance action failed: errore nella visualizzazione del risultato. [Mostra dettagli] -> log tecnico." } catch { }
        }
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label "Maintenance: $ActionId" -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1', 'State\ActionHistory.ps1', 'Maintenance\PendingStore.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{
            WOU_HISTORY_ROOT = $Script:WOU_HISTORY_ROOT
            WOU_PENDING_ROOT = $Script:WOU_PENDING_ROOT
            WOU_LOGS_ROOT    = $Script:WOU_LOGS_ROOT
            ActionId         = $ActionId
            DiagResult       = (Get-WouCurrentMaintenanceDiag)
        } `
        -ScriptBlock {
            # Log SINCRONI dentro il worker (runspace separato) - richiede
            # Logs\Logging.ps1 tra i RequiredScripts (prima assente: il
            # worker Maintenance non poteva loggare nulla di se stesso).
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_WORKER_START"
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_WORKER_ACTION_ID ActionId=$ActionId"
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_BACKEND_ENTER ActionId=$ActionId"
            $manualResult = Invoke-WouMaintenanceActionManual -ActionId $ActionId -DiagnosticsResult $DiagResult -Confirmed
            $result = $manualResult.Result
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_BACKEND_RESULT ActionId=$ActionId Status=$($result.Status) VerificationStatus=$($result.VerificationStatus)"
            Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'MaintenanceAction' -Action $ActionId -Outcome $result.Status -RebootRequired $result.RebootRequired -Details $result.OutputSummary) | Out-Null
            if ($result.Status -eq 'PendingReboot') {
                Add-WouPendingAction -Root $WOU_PENDING_ROOT -PendingAction (New-WouPendingAction -ActionId $ActionId -Reason "Completata con esito PendingReboot dalla GUI" -RequiresReboot $true -VerifyAfterReboot $true) | Out-Null
            }
            return $result
        } -OnComplete $onCompleteBlock

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MAINT_AFTER_ASYNC_SUBMIT ActionId=$ActionId"
}


function Invoke-WouDeepVerifyGuiAction {
    <#
      TASK 21B-C: Deep Verify - orchestratore LEGGERO (Maintenance\DeepVerify.ps1,
      MAI un nuovo engine) reso raggiungibile dalla GUI. Riusa
      ESCLUSIVAMENTE Invoke-WouDeepVerify (che a sua volta riusa
      Invoke-WouMaintenanceActionManual, TASK 19 invariata) - nessuna
      nuova logica di scansione qui, solo orchestrazione GUI.

      Chiamata da un pulsante STATICO (BtnDeepVerify, definito in XAML),
      MAI dinamicamente creato - Add_Click diretto, senza .GetNewClosure()
      sul pulsante stesso (stesso pattern gia' affidabile di
      BtnMaintenanceRefresh, confermato su Windows reale). Solo lo
      scriptblock -OnComplete usa .GetNewClosure() esplicito per
      catturare $DialogWindow/$OutputControl per valore - stesso fix
      gia' verificato empiricamente per Invoke-WouMaintenanceGuiAction.

      Prima di partire, mostra ESPLICITAMENTE cosa verra' eseguito (i 3
      step con le loro TimeClass REALI dal catalogo, mai una stima di
      durata inventata) e che l'operazione puo' richiedere molto tempo -
      MAI eseguito senza conferma. Non esegue MAI automaticamente
      DISM RestoreHealth/ScheduleChkdskRepair/CHKDSK /f - solo
      Recommendation, mai un repair.
    #>
    param(
        [Parameter(Mandatory = $true)]$DialogWindow,
        [Parameter(Mandatory = $true)]$OutputControl,
        $ProgressTextControl = $null
    )

    # BUG REALE TROVATO IN TEST (Windows reale, TASK 21B-C fix successivo):
    # "Termine 'Get-WouDeepVerifySteps' non riconosciuto" - ROOT CAUSE
    # confermata: Maintenance\DeepVerify.ps1 (modulo proprietario di
    # questa e Invoke-WouDeepVerify) era presente SOLO nei -RequiredScripts
    # del worker ASINCRONO (caricato in una runspace SEPARATA, che non
    # condivide memoria con la UI) - ma Get-WouDeepVerifySteps viene
    # chiamata SINCRONAMENTE qui, nel thread UI, per costruire il testo
    # di conferma PRIMA ANCORA che il worker parta - non era mai stato
    # dot-sourced nel runspace UI principale. Fix: aggiunto il dot-source
    # di Maintenance\DeepVerify.ps1 in testa a questo stesso file
    # (accanto a Maintenance\MaintenanceEngine.ps1, gia' presente li' per
    # lo stesso identico motivo) - UNICA fonte di verita' per
    # Get-WouDeepVerifySteps/Invoke-WouDeepVerify, semplicemente caricata
    # in ENTRAMBI i contesti (thread UI + runspace worker), esattamente
    # come MaintenanceEngine.ps1 gia' fa - mai una duplicazione di
    # codice, solo lo stesso file dot-sourced dove serve davvero.
    #
    # Controllo esplicito difensivo (richiesto per rendere questo
    # specifico scenario immediatamente riconoscibile nel log tecnico,
    # distinto da altri errori generici del click handler) - se in
    # futuro questo dovesse mai regredire, il log lo dice chiaramente
    # invece di un generico "term not recognized".
    if (-not (Get-Command -Name 'Get-WouDeepVerifySteps' -ErrorAction SilentlyContinue)) {
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "DEEPVERIFY_MODULE_LOAD_ERROR Maintenance\DeepVerify.ps1 non risulta caricato nel thread UI - Get-WouDeepVerifySteps non risolvibile."
        Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Deep Verify failed: modulo non caricato correttamente. [Mostra dettagli] -> log tecnico."
        return
    }

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_BEFORE_CONFIRM"

    $steps = @(Get-WouDeepVerifySteps)
    $stepsText = ($steps | ForEach-Object { "  - $($_.Title) (TimeClass=$($_.TimeClass))" }) -join "`n"
    $confirmText = "Questa verifica puo' richiedere molto tempo.`n`nVerranno eseguiti, in sequenza:`n$stepsText`n`nSola verifica - nessuna riparazione verra' eseguita automaticamente. Se viene trovato un problema, verra' solo suggerita l'azione di riparazione corrispondente (disponibile in Advanced).`n`nProcedere?"
    $confirm = [System.Windows.MessageBox]::Show($confirmText, "Conferma - Deep Verify", 'YesNo', 'Question')
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_AFTER_CONFIRM Result=$confirm"
    if ($confirm -ne 'Yes') { return }

    $onCompleteBlock = {
        param($DeepVerifyResult)
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_ONCOMPLETE" } catch { }
        try {
            if ($null -eq $DeepVerifyResult) {
                Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Deep Verify failed: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }
            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add("Deep Verify completato - Esito complessivo: $($DeepVerifyResult.OverallStatus)")
            foreach ($s in @($DeepVerifyResult.Steps)) {
                $lines.Add("  [$($s.ActionId)] Status=$($s.Status) VerificationStatus=$($s.VerificationStatus)")
            }
            if (@($DeepVerifyResult.Recommendations).Count -gt 0) {
                $lines.Add("")
                $lines.Add("Trovati problemi - azioni di riparazione consigliate (disponibili in Advanced, mai eseguite automaticamente):")
                foreach ($rec in @($DeepVerifyResult.Recommendations)) {
                    $lines.Add("  - $($rec.RecommendedActionTitle) (rilevato da $($rec.SourceActionId))")
                }
            } else {
                $lines.Add("")
                $lines.Add("Nessun problema rilevato.")
            }
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "DEEPVERIFY_ONERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Deep Verify failed: errore nella visualizzazione del risultato. [Mostra dettagli] -> log tecnico." } catch { }
        }
    }.GetNewClosure()

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_BEFORE_ASYNC"
    Invoke-WouGuiActionAsync -Label 'Deep Verify' -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1', 'Maintenance\DeepVerify.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT } `
        -ScriptBlock {
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_WORKER_START"
            $result = Invoke-WouDeepVerify -Confirmed
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_WORKER_RESULT OverallStatus=$($result.OverallStatus) Recommendations=$(@($result.Recommendations).Count)"
            return $result
        } -OnComplete $onCompleteBlock
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "DEEPVERIFY_AFTER_ASYNC_SUBMIT"
}


function Invoke-WouMemoryDiagnosticGuiAction {
    <#
      TASK 3.1 delta - "Test memoria RAM": richiama semplicemente
      mdsched.exe (Diagnostics\ReportExport.ps1\Start-WouMemoryDiagnostic),
      nessun nuovo motore. Sincrono (Start-Process ritorna subito, mai
      un'attesa) - avviso chiaro PRIMA che lo strumento nativo apra la
      propria finestra (che chiedera' un riavvio, mai avviato in
      silenzio da WinOpt). Pulsante della Home (non di un dialog
      secondario) - usa Write-WouOutput, stesso pattern gia' in uso da
      Quick Check/Full Audit.
    #>
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MEMDIAG_BEFORE_CONFIRM"
    $confirm = [System.Windows.MessageBox]::Show(
        "Verra' avviato lo strumento nativo di Windows per il test della memoria RAM.`n`nRichiede un riavvio per l'esecuzione effettiva del test - nessun riavvio verra' avviato automaticamente, sarai tu a scegliere quando farlo dalla finestra dello strumento.`n`nProcedere?",
        "Conferma - Test memoria RAM", 'YesNo', 'Question')
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MEMDIAG_AFTER_CONFIRM Result=$confirm"
    if ($confirm -ne 'Yes') { return }

    try {
        Start-WouMemoryDiagnostic
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "MEMDIAG_STARTED"
        Write-WouOutput -Text "Diagnostica memoria Windows avviata in una finestra separata."
    } catch {
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "MEMDIAG_ERROR Error=$($_.Exception.Message)"
        Write-WouOutput -Text "Impossibile avviare la diagnostica memoria. [Mostra dettagli] -> log tecnico."
    }
}


function Invoke-WouExportReportGuiAction {
    <#
      TASK 3.1 delta - "Esporta report diagnostico": riusa
      Invoke-WouDiagnosticsExport (Diagnostics\ReportExport.ps1), che a
      sua volta riusa Invoke-WouDiagnostics -Mode Full esistente - nessuna
      raccolta dati duplicata qui, solo orchestrazione GUI. Cartella di
      destinazione fissa e nota (Documenti\WinOpt\Report), aperta in
      Esplora File al completamento cosi' l'utente trova subito i file.
      Pulsante della Home - usa Write-WouOutput, stesso pattern di Quick
      Check/Full Audit (mai Write-WouDialogOutput, che e' per i dialog
      secondari).
    #>
    param($ProgressTextControl = $null)

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "EXPORTREPORT_BEFORE_ASYNC"

    Invoke-WouGuiActionAsync -Label 'Esporta report' -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Diagnostics\ReportExport.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT } `
        -ScriptBlock {
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "EXPORTREPORT_WORKER_START"
            $outDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WinOpt\Report'
            $result = Invoke-WouDiagnosticsExport -OutputDirectory $outDir
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "EXPORTREPORT_WORKER_RESULT Html=$($result.HtmlPath)"
            return $result
        } -OnComplete {
            param($ExportResult)
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "EXPORTREPORT_ONCOMPLETE" } catch { }
            if ($null -eq $ExportResult) {
                Write-WouOutput -Text "Esportazione report fallita: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }
            Write-WouOutput -Text "Report esportato:`r`n  $($ExportResult.HtmlPath)`r`n  $($ExportResult.JsonPath)"
            try { Start-Process -FilePath (Split-Path -Path $ExportResult.HtmlPath -Parent) } catch { }
        }
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "EXPORTREPORT_AFTER_ASYNC_SUBMIT"
}


function Invoke-WouAppxDebloatGuiAction {
    <#
      TASK 3.1 delta - AppX Debloat: riusa ESCLUSIVAMENTE
      Invoke-WouAppxDebloat (Domains\AppxDebloatDomain.ps1) - nessuna
      nuova logica di rimozione qui, solo orchestrazione GUI. Mostra
      ESPLICITAMENTE il conteggio di app coinvolte (dal catalogo Core
      reale, mai un numero inventato) prima di procedere - mai eseguito
      senza conferma, coerente con "rimozione software" (non un
      semplice tweak di configurazione).
    #>
    param(
        [Parameter(Mandatory = $true)]$DialogWindow,
        [Parameter(Mandatory = $true)]$OutputControl,
        $ProgressTextControl = $null
    )

    if (-not (Get-Command -Name 'Get-WouAppxDebloatDefaultCatalog' -ErrorAction SilentlyContinue)) {
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "APPXDEBLOAT_MODULE_LOAD_ERROR"
        Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "AppX Debloat failed: modulo non caricato correttamente. [Mostra dettagli] -> log tecnico."
        return
    }

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "APPXDEBLOAT_BEFORE_CONFIRM"
    $catalog = @(Get-WouAppxDebloatDefaultCatalog)
    $namesText = ($catalog | Select-Object -First 8 | ForEach-Object { "  - $($_.Name)" }) -join "`n"
    $moreText = if ($catalog.Count -gt 8) { "`n  ... e altre $($catalog.Count - 8)" } else { '' }
    $confirmText = "Verranno rimosse le AppX opzionali gia' presenti su questo PC (se assenti, nessuna azione - $($catalog.Count) voci candidate in totale):`n$namesText$moreText`n`nStore, Edge, WebView2, Defender, Windows Update e i componenti strutturali di Windows non vengono mai toccati.`n`nProcedere?"
    $confirm = [System.Windows.MessageBox]::Show($confirmText, "Conferma - AppX Debloat", 'YesNo', 'Question')
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "APPXDEBLOAT_AFTER_CONFIRM Result=$confirm"
    if ($confirm -ne 'Yes') { return }

    $onCompleteBlock = {
        param($DebloatResult)
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "APPXDEBLOAT_ONCOMPLETE" } catch { }
        try {
            if ($null -eq $DebloatResult) {
                Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "AppX Debloat failed: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }
            $s = $DebloatResult.Summary
            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add("AppX Debloat completato: $($s.Removed) rimosse, $($s.AlreadyRemoved) gia' assenti, $($s.Failed) fallite.")
            foreach ($r in @($DebloatResult.Results | Where-Object { $_.Outcome -eq 'Removed' })) { $lines.Add("  - $($r.Name): rimossa") }
            foreach ($r in @($DebloatResult.Results | Where-Object { $_.Outcome -eq 'Failed' })) { $lines.Add("  - $($r.Name): fallita ($($r.ErrorMessage))") }
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "APPXDEBLOAT_ONERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "AppX Debloat: errore nella visualizzazione del risultato. [Mostra dettagli] -> log tecnico." } catch { }
        }
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label 'AppX Debloat' -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Domains\AppxDebloatDomain.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT } `
        -ScriptBlock {
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "APPXDEBLOAT_WORKER_START"
            $result = Invoke-WouAppxDebloat
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "APPXDEBLOAT_WORKER_RESULT Removed=$($result.Summary.Removed) Failed=$($result.Summary.Failed)"
            return $result
        } -OnComplete $onCompleteBlock
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "APPXDEBLOAT_AFTER_ASYNC_SUBMIT"
}


function Invoke-WouStartupOptimizerGuiAction {
    <#
      TASK 3.1 delta - Startup Optimizer: riusa ESCLUSIVAMENTE
      Invoke-WouStartupOptimize (Domains\StartupOptimizerDomain.ps1) -
      nessuna nuova logica qui, solo orchestrazione GUI. Mostra
      esplicitamente che disabilita (mai cancella) e solo la fascia
      ristretta di voci candidate prima di procedere.
    #>
    param(
        [Parameter(Mandatory = $true)]$DialogWindow,
        [Parameter(Mandatory = $true)]$OutputControl,
        $ProgressTextControl = $null
    )

    if (-not (Get-Command -Name 'Invoke-WouStartupOptimize' -ErrorAction SilentlyContinue)) {
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "STARTUPOPT_MODULE_LOAD_ERROR"
        Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Startup Optimizer failed: modulo non caricato correttamente. [Mostra dettagli] -> log tecnico."
        return
    }

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "STARTUPOPT_BEFORE_CONFIRM"
    $confirmText = "Verranno DISATTIVATE (mai cancellate) solo le voci di avvio automatico chiaramente non necessarie (updater/tray di terze parti gia' installati - se assenti, nessuna azione). Sicurezza, driver e componenti Windows non vengono mai toccati. Riattivabile in ogni momento.`n`nProcedere?"
    $confirm = [System.Windows.MessageBox]::Show($confirmText, "Conferma - Startup Optimizer", 'YesNo', 'Question')
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "STARTUPOPT_AFTER_CONFIRM Result=$confirm"
    if ($confirm -ne 'Yes') { return }

    $onCompleteBlock = {
        param($StartupResult)
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "STARTUPOPT_ONCOMPLETE" } catch { }
        try {
            if ($null -eq $StartupResult) {
                Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Startup Optimizer failed: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }
            $s = $StartupResult.Summary
            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add("Startup Optimizer completato: $($s.TotalEntries) voci lette, $($s.CandidateEntries) candidate, $($s.Disabled) disattivate, $($s.AlreadyDisabled) gia' disattive, $($s.Failed) fallite.")
            foreach ($r in @($StartupResult.Results | Where-Object { $_.Outcome -eq 'Disabled' })) { $lines.Add("  - $($r.Name): disattivata") }
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "STARTUPOPT_ONERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Startup Optimizer: errore nella visualizzazione del risultato. [Mostra dettagli] -> log tecnico." } catch { }
        }
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label 'Startup Optimizer' -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Domains\StartupOptimizerDomain.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT } `
        -ScriptBlock {
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "STARTUPOPT_WORKER_START"
            $result = Invoke-WouStartupOptimize
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "STARTUPOPT_WORKER_RESULT Disabled=$($result.Summary.Disabled) Failed=$($result.Summary.Failed)"
            return $result
        } -OnComplete $onCompleteBlock
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "STARTUPOPT_AFTER_ASYNC_SUBMIT"
}


function Invoke-WouOneDriveGuiAction {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Off', 'On', 'Uninstall')][string]$Mode,
        [Parameter(Mandatory = $true)]$DialogWindow,
        [Parameter(Mandatory = $true)]$OutputControl,
        $ProgressTextControl = $null,
        [switch]$ConfirmInstall
    )

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_BEFORE_ASYNC Mode=$Mode ConfirmInstall=$([bool]$ConfirmInstall)"

    $onCompleteBlock = {
        param($OdResult)
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_ONCOMPLETE" } catch { }
        try {
            if ($null -eq $OdResult) {
                Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "OneDrive action failed: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }

            # TASK 3.1 delta: Mode='On' passa da Invoke-WouOneDriveActivate,
            # che ritorna Phase/InstallOutcome/RevertResult - un formato
            # DIVERSO dal risultato diretto di Apply/Revert (Mode='Off',
            # invariato). Distinzione esplicita, mai un campo assunto
            # presente senza verifica.
            if ($OdResult.PSObject.Properties.Name -contains 'RevertResult') {
                if ($OdResult.Phase -eq 'NotInstalled') {
                    $msgResult = [System.Windows.MessageBox]::Show(
                        'OneDrive non è installato su questo PC. Vuoi installarlo ora e attivarlo?',
                        'WinOpt - OneDrive non installato', 'YesNo', 'Question')
                    if ($msgResult -eq 'Yes') {
                        Invoke-WouOneDriveGuiAction -Mode 'On' -DialogWindow $DialogWindow -OutputControl $OutputControl -ProgressTextControl $ProgressTextControl -ConfirmInstall
                    } else {
                        Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "OneDrive non è installato. Nessuna azione eseguita."
                    }
                    return
                }
                if ($OdResult.Phase -eq 'InstallFailed') {
                    $installMsg = if ($OdResult.InstallOutcome) { "$($OdResult.InstallOutcome.Outcome) - $($OdResult.InstallOutcome.ErrorMessage)" } else { 'motivo sconosciuto' }
                    Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Installazione di OneDrive non riuscita: $installMsg"
                    return
                }
                # Phase='Activate': stessa presentazione gia' usata per
                # Apply/Revert diretti, applicata a RevertResult.
                $OdResult = $OdResult.RevertResult
            }

            $lines = New-Object System.Collections.Generic.List[string]
            $lines.Add("[$($OdResult.Phase)] Result=$($OdResult.Result)")
            if ($OdResult.Reason) { $lines.Add($OdResult.Reason) }
            if ($OdResult.PSObject.Properties.Name -contains 'PlanOutcome' -and $OdResult.PlanOutcome) { $lines.Add("PlanOutcome=$($OdResult.PlanOutcome)") }
            if ($OdResult.PSObject.Properties.Name -contains 'Rows') {
                foreach ($row in @($OdResult.Rows)) {
                    $lines.Add("  $($row.Property): $($row.ExecutionOutcome) (Previous=$($row.PreviousValue) Target=$($row.TargetValue) Actual=$($row.ActualValue))")
                }
            }
            if ($OdResult.PSObject.Properties.Name -contains 'ErrorMessage' -and $OdResult.ErrorMessage) {
                $lines.Add("Dettaglio: $($OdResult.ErrorMessage)")
            }
            if ($OdResult.PSObject.Properties.Name -contains 'ExecutablePresent') {
                $lines.Add("")
                $lines.Add("Verify: OneDrive installato = $($OdResult.ExecutablePresent)")
                if ($OdResult.PSObject.Properties.Name -contains 'ProcessRunning') {
                    $procLine = if ($OdResult.ProcessRunning) { "Verify: processo OneDrive attivo" } else { "Verify: processo OneDrive NON avviato" }
                    if ($OdResult.PSObject.Properties.Name -contains 'ProcessStartAttempted' -and $OdResult.ProcessStartAttempted -and -not $OdResult.ProcessRunning -and $OdResult.ProcessStartReason) {
                        $procLine += " ($($OdResult.ProcessStartReason))"
                    }
                    $lines.Add($procLine)
                }
            }
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "ONEDRIVE_ONERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "OneDrive action failed: errore nella visualizzazione del risultato. [Mostra dettagli] -> log tecnico." } catch { }
        }
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label "OneDrive: $Mode" -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Core\StateStore.ps1', 'Core\AdoptionStore.ps1', 'Core\RestoreEngine.ps1', 'Core\VerifyEngine.ps1', 'Core\PolicyEngine.ps1', 'Core\PlanExecutor.ps1', 'Core\DomainAdoptionWorkflow.ps1', 'Domains\WindowsBaselineDomain.ps1', 'Domains\OneDriveDomain.ps1', 'Domains\SoftwareManager.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT; Mode = $Mode; WOU_STATE_PATH = $Script:WOU_STATE_PATH; WOU_ADOPTION_ROOT = $Script:WOU_ADOPTION_ROOT; ConfirmInstall = [bool]$ConfirmInstall } `
        -ScriptBlock {
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_WORKER_START Mode=$Mode ConfirmInstall=$ConfirmInstall"
            $result = if ($Mode -eq 'Off') {
                Invoke-WouOneDriveApply -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT
            } elseif ($Mode -eq 'Uninstall') {
                Invoke-WouOneDriveUninstall -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT
            } else {
                Invoke-WouOneDriveActivate -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT -ConfirmInstall:$ConfirmInstall
            }
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_WORKER_RESULT Mode=$Mode"
            return $result
        } -OnComplete $onCompleteBlock
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_AFTER_ASYNC_SUBMIT Mode=$Mode"
}


function Show-WouOneDriveDialog {
    <#
      TASK 21B-E: dialog OneDrive - stato ATTIVO/DISATTIVATO letto
      sincronamente all'apertura (lettura veloce, sola lettura - mai
      un'azione), pulsanti [DISATTIVA]/[RIATTIVA] STATICI (definiti in
      XAML, Add_Click diretto - stesso pattern gia' validato per Deep
      Verify, nessun dato per-riga da catturare).

      MAI un kill automatico di OneDrive.exe: se il processo risulta in
      esecuzione al momento di DISATTIVA, viene mostrato un avviso
      SEPARATO che chiede se tentare uno shutdown SUPPORTATO
      (OneDrive.exe /shutdown, switch ufficiale Microsoft) - l'utente
      puo' sempre rifiutare e procedere comunque (la policy/i servizi/il
      task vengono comunque applicati, il pieno effetto si avra' al
      prossimo riavvio di OneDrive).
    #>
    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - OneDrive" Height="480" Width="620"
        WindowStartupLocation="CenterOwner" Background="{DynamicResource WouBackground}">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="OneDrive" FontSize="18" FontWeight="Bold" Margin="0,0,0,8"/>
    <TextBlock Grid.Row="1" Name="OneDriveStatusText" FontSize="13" Margin="0,0,0,4"/>
    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,8,0,0">
      <TextBlock Name="OneDriveProgressText" Foreground="DarkOrange" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <Button Name="BtnOneDriveOff" Content="DISATTIVA" Width="130" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnOneDriveOn" Content="RIATTIVA" Width="130" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnOneDriveUninstall" Content="DISINSTALLA" Width="130" Height="28"/>
    </StackPanel>
    <TextBox Grid.Row="4" Name="OneDriveOutputBox" Margin="0,8,0,0" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"/>
  </Grid>
</Window>
'@
    $dlgReader = New-Object System.Xml.XmlNodeReader $dlgXaml
    $dlg = [Windows.Markup.XamlReader]::Load($dlgReader)
    $dlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON } } catch { }
    # TASK 1.1 FINAL UI PASS: i dialog secondari sono finestre SEPARATE
    # (root distinte dell'albero visivo) - DynamicResource non si
    # propaga automaticamente da $window.Resources anche se "Owned" -
    # si riusa la STESSA ResourceDictionary gia' risolta per il tema
    # corrente (mai una nuova istanza/una copia), cosi' un eventuale
    # cambio tema futuro resterebbe coerente ovunque.
    if ($window.Resources.MergedDictionaries.Count -gt 0) {
        foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }
    }

    $statusText   = $dlg.FindName('OneDriveStatusText')
    $dlgProgress  = $dlg.FindName('OneDriveProgressText')
    $dlgOutput    = $dlg.FindName('OneDriveOutputBox')
    $btnOff         = $dlg.FindName('BtnOneDriveOff')
    $btnOn          = $dlg.FindName('BtnOneDriveOn')
    $btnOdUninstall = $dlg.FindName('BtnOneDriveUninstall')

    try {
        $status = Get-WouOneDriveStatus
        $installed = Test-WouOneDriveExecutablePresent
        $stateText = if (-not $installed) { 'NON INSTALLATO' } elseif ($status.OverallOff) { 'DISATTIVATO' } else { 'ATTIVO' }
        $procText = if ($status.ProcessRunning) { ' - OneDrive.exe in esecuzione' } else { ' - OneDrive.exe non in esecuzione' }
        $statusText.Text = "Stato attuale: $stateText$procText"
    } catch {
        $statusText.Text = "Stato attuale: non determinabile"
    }

    $btnOff.Add_Click({
        try {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_BEFORE_CONFIRM Mode=Off"
            $procRunning = Test-WouOneDriveProcessRunning
            if ($procRunning) {
                $shutdownConfirm = [System.Windows.MessageBox]::Show(
                    "OneDrive.exe risulta in esecuzione.`n`nLa disattivazione verra' comunque applicata (policy/servizi/task), ma avra' pieno effetto solo dopo che OneDrive verra' riavviato.`n`nVuoi che WinOpt tenti ora uno shutdown SUPPORTATO di OneDrive (OneDrive.exe /shutdown - lo switch ufficiale Microsoft per un arresto pulito, MAI una terminazione forzata)?`n`nPuoi anche rifiutare e chiudere OneDrive manualmente in seguito.",
                    "OneDrive in esecuzione", 'YesNo', 'Warning')
                if ($shutdownConfirm -eq 'Yes') {
                    $shutdownResult = Stop-WouOneDriveProcessGracefully
                    if ($shutdownResult.Success) {
                        Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Richiesto uno shutdown pulito di OneDrive (/shutdown)."
                    } else {
                        Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Shutdown pulito non riuscito: $($shutdownResult.Reason). Si procede comunque con la disattivazione."
                    }
                }
            }
            $confirm = [System.Windows.MessageBox]::Show(
                "Disattivare la sincronizzazione OneDrive?`n`nVerranno modificati: policy di sistema, avvio dei servizi di sincronizzazione, e il task di aggiornamento automatico.`n`nNESSUN file sincronizzato verra' toccato. NESSUNA disinstallazione. Reversibile tramite RIATTIVA.",
                "Conferma - OneDrive DISATTIVA", 'YesNo', 'Question')
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_AFTER_CONFIRM Mode=Off Result=$confirm"
            if ($confirm -ne 'Yes') { return }
            Invoke-WouOneDriveGuiAction -Mode 'Off' -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "ONEDRIVE_CLICK_ERROR Mode=Off Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "OneDrive action failed: $($_.Exception.Message)" } catch { }
        }
    })

    $btnOn.Add_Click({
        try {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_BEFORE_CONFIRM Mode=On"
            $confirm = [System.Windows.MessageBox]::Show(
                "Riattivare OneDrive?`n`nSe OneDrive è installato verrà abilitato e avviato. Se non è installato verrà proposta la reinstallazione.",
                "Conferma - OneDrive RIATTIVA", 'YesNo', 'Question')
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_AFTER_CONFIRM Mode=On Result=$confirm"
            if ($confirm -ne 'Yes') { return }
            Invoke-WouOneDriveGuiAction -Mode 'On' -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "ONEDRIVE_CLICK_ERROR Mode=On Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "OneDrive action failed: $($_.Exception.Message)" } catch { }
        }
    })

    $btnOdUninstall.Add_Click({
        try {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_BEFORE_CONFIRM Mode=Uninstall"
            $confirm = [System.Windows.MessageBox]::Show(
                "DISINSTALLARE completamente OneDrive da questo PC?`n`nVerra' chiuso in modo ordinato, rimosso tramite l'uninstaller nativo di Windows, nascosto da Esplora File e bloccato via policy.`n`nNessun file locale nella tua cartella OneDrive verra' cancellato. Potrai sempre reinstallarlo in futuro dal pulsante RIATTIVA.`n`nProcedere?",
                "Conferma - OneDrive DISINSTALLA", 'YesNo', 'Warning')
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "ONEDRIVE_AFTER_CONFIRM Mode=Uninstall Result=$confirm"
            if ($confirm -ne 'Yes') { return }
            Invoke-WouOneDriveGuiAction -Mode 'Uninstall' -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "ONEDRIVE_CLICK_ERROR Mode=Uninstall Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "OneDrive action failed: $($_.Exception.Message)" } catch { }
        }
    })

    $dlg.ShowDialog() | Out-Null
}


function Invoke-WouCleanGuiAction {
    <#
      TASK 21B-D: Clean - recupero concettuale del vecchio 40_CLEAN\SAFE.ps1
      (MASTER), nuove Maintenance Action moderne (Maintenance\CleanActions.ps1,
      nuovo file). Riusa ESCLUSIVAMENTE Invoke-WouCleanCategoryExecute/
      Measure-WouCleanCategorySize - nessuna nuova logica di cancellazione
      qui, solo orchestrazione GUI. Stesso pattern gia' validato per
      Invoke-WouDeepVerifyGuiAction: funzione TOP-LEVEL, -OnComplete con
      .GetNewClosure() esplicito, $DialogWindow/$OutputControl passati
      come parametri (mai impliciti).

      -Mode 'Analyze': sola lettura, MAI una cancellazione (Measure-WouCleanCategorySize).
      -Mode 'Execute': cancellazione reale (Invoke-WouCleanCategoryExecute),
      SOLO dopo conferma esplicita gia' ricevuta dal chiamante - ogni
      risultato viene storicizzato in History, come le altre action GUI.
    #>
    param(
        [Parameter(Mandatory = $true)][string[]]$CategoryIds,
        [Parameter(Mandatory = $true)][ValidateSet('Analyze', 'Execute')][string]$Mode,
        [Parameter(Mandatory = $true)]$DialogWindow,
        [Parameter(Mandatory = $true)]$OutputControl,
        $ProgressTextControl = $null
    )

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "CLEAN_BEFORE_ASYNC Mode=$Mode Categories=$($CategoryIds -join ',')"

    $onCompleteBlock = {
        param($CleanResults)
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "CLEAN_ONCOMPLETE" } catch { }
        try {
            if ($null -eq $CleanResults) {
                Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Clean failed: operazione non completata. [Mostra dettagli] -> log tecnico."
                return
            }
            $lines = New-Object System.Collections.Generic.List[string]
            if ($Mode -eq 'Analyze') {
                $lines.Add("Analisi completata (nessun file cancellato):")
                foreach ($r in @($CleanResults)) {
                    $sizeText = if ($r.Status -eq 'Skipped') { $r.ErrorMessage } else { Format-WouCleanBytes -Bytes $r.SizeBytes }
                    $lines.Add("  [$($r.CategoryId)] $sizeText ($($r.ItemCount) elementi)")
                }
            } else {
                $lines.Add("Pulizia completata:")
                foreach ($r in @($CleanResults)) {
                    $lines.Add("  [$($r.ActionId)] Status=$($r.Status) - $($r.OutputSummary)")
                    if ($r.ErrorMessage) { $lines.Add("    Dettagli: $($r.ErrorMessage)") }
                }
            }
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "CLEAN_ONERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Clean failed: errore nella visualizzazione del risultato. [Mostra dettagli] -> log tecnico." } catch { }
        }
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label "Clean: $Mode" -ProgressTextControl $ProgressTextControl `
        -RequiredScripts @('Maintenance\MaintenanceEngine.ps1', 'Maintenance\CleanActions.ps1', 'State\ActionHistory.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT; WOU_HISTORY_ROOT = $Script:WOU_HISTORY_ROOT; CategoryIds = $CategoryIds; Mode = $Mode } `
        -ScriptBlock {
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "CLEAN_WORKER_START Mode=$Mode"
            $results = @()
            foreach ($catId in $CategoryIds) {
                if ($Mode -eq 'Analyze') {
                    $results += (Measure-WouCleanCategorySize -CategoryId $catId)
                } else {
                    $r = Invoke-WouCleanCategoryExecute -CategoryId $catId
                    $results += $r
                    Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'Clean' -Action $catId -Outcome $r.Status -RebootRequired $false -Details $r.OutputSummary) | Out-Null
                }
            }
            Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "CLEAN_WORKER_RESULT Mode=$Mode Count=$(@($results).Count)"
            return $results
        } -OnComplete $onCompleteBlock
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "CLEAN_AFTER_ASYNC_SUBMIT Mode=$Mode"
}


function Show-WouCleanDialog {
    <#
      TASK 21B-D: dialog secondario Clean - selezione esplicita per
      categoria (mai una pulizia cieca), checkbox dinamiche con .Tag
      (stesso pattern gia' validato per Software - mai un binding WPF).
      Pulsanti "Analizza"/"Pulisci selezionati" STATICI (definiti in
      XAML) - Add_Click diretto, mai .GetNewClosure() su di essi (non
      necessario, nessun dato per-riga da catturare - le checkbox
      vengono lette DOPO il click, per iterazione, stesso pattern gia'
      validato per il dialog Software).
    #>
    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - Clean" Height="560" Width="620"
        WindowStartupLocation="CenterOwner" Background="{DynamicResource WouBackground}">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="Clean" FontSize="18" FontWeight="Bold" Margin="0,0,0,8"/>
    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
      <StackPanel Name="CleanListPanel"/>
    </ScrollViewer>
    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,8,0,0">
      <TextBlock Name="CleanProgressText" Foreground="DarkOrange" VerticalAlignment="Center"/>
    </StackPanel>
    <StackPanel Grid.Row="3" Orientation="Horizontal" Margin="0,4,0,0">
      <Button Name="BtnCleanAnalyze" Content="Analizza" Width="140" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnCleanExecute" Content="Pulisci selezionati" Width="160" Height="28"/>
    </StackPanel>
    <TextBox Grid.Row="4" Name="CleanOutputBox" Height="150" Margin="0,8,0,0" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"/>
  </Grid>
</Window>
'@
    $dlgReader = New-Object System.Xml.XmlNodeReader $dlgXaml
    $dlg = [Windows.Markup.XamlReader]::Load($dlgReader)
    $dlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON } } catch { }
    # TASK 1.1 FINAL UI PASS: i dialog secondari sono finestre SEPARATE
    # (root distinte dell'albero visivo) - DynamicResource non si
    # propaga automaticamente da $window.Resources anche se "Owned" -
    # si riusa la STESSA ResourceDictionary gia' risolta per il tema
    # corrente (mai una nuova istanza/una copia), cosi' un eventuale
    # cambio tema futuro resterebbe coerente ovunque.
    if ($window.Resources.MergedDictionaries.Count -gt 0) {
        foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }
    }

    $listPanel     = $dlg.FindName('CleanListPanel')
    $dlgProgress   = $dlg.FindName('CleanProgressText')
    $dlgOutput     = $dlg.FindName('CleanOutputBox')
    $btnAnalyze    = $dlg.FindName('BtnCleanAnalyze')
    $btnExecute    = $dlg.FindName('BtnCleanExecute')

    $catalog = @(Get-WouCleanCategoryCatalog)
    $standardCats = @($catalog | Where-Object { -not $_.IsAdvanced })
    $advancedCats = @($catalog | Where-Object { $_.IsAdvanced })

    foreach ($cat in $standardCats) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = "$($cat.Title) (RiskLevel=$($cat.RiskLevel))"
        $cb.ToolTip = $cat.Description
        $cb.IsChecked = $cat.DefaultSelected
        $cb.Tag = $cat.Id
        $cb.Margin = '4,3,0,3'
        $cb.SetResourceReference([System.Windows.Controls.CheckBox]::ForegroundProperty, 'WouTextPrimary')
        [void]$listPanel.Children.Add($cb)
    }
    if ($advancedCats.Count -gt 0) {
        $advHeader = New-Object System.Windows.Controls.TextBlock
        $advHeader.Text = 'Advanced'
        $advHeader.FontWeight = 'Bold'
        $advHeader.Margin = '0,14,0,4'
        $advHeader.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextPrimary')
        [void]$listPanel.Children.Add($advHeader)
        foreach ($cat in $advancedCats) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Content = "$($cat.Title) (RiskLevel=$($cat.RiskLevel)) - non consigliato come manutenzione ordinaria"
            $cb.ToolTip = $cat.Description
            $cb.IsChecked = $cat.DefaultSelected
            $cb.Tag = $cat.Id
            $cb.Margin = '4,3,0,3'
            $cb.SetResourceReference([System.Windows.Controls.CheckBox]::ForegroundProperty, 'WouTextPrimary')
            [void]$listPanel.Children.Add($cb)
        }
    }

    function Get-WouCleanSelectedCategoryIds {
        return @($listPanel.Children | Where-Object { $_ -is [System.Windows.Controls.CheckBox] -and $_.IsChecked -eq $true } | ForEach-Object { $_.Tag })
    }

    $btnAnalyze.Add_Click({
        try {
            $selected = @(Get-WouCleanSelectedCategoryIds)
            if ($selected.Count -eq 0) {
                Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Nessuna categoria selezionata."
                return
            }
            Invoke-WouCleanGuiAction -CategoryIds $selected -Mode 'Analyze' -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "CLEAN_CLICK_ERROR Mode=Analyze Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Clean failed: $($_.Exception.Message)" } catch { }
        }
    })

    $btnExecute.Add_Click({
        try {
            $selected = @(Get-WouCleanSelectedCategoryIds)
            if ($selected.Count -eq 0) {
                Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Nessuna categoria selezionata."
                return
            }
            $catalog2 = @(Get-WouCleanCategoryCatalog)
            $titles = @($selected | ForEach-Object { $id = $_; ($catalog2 | Where-Object { $_.Id -eq $id } | Select-Object -First 1).Title })
            $confirmText = "Verranno pulite le seguenti categorie:`n`n" + (($titles | ForEach-Object { "  - $_" }) -join "`n") + "`n`nProcedere?"
            $confirm = [System.Windows.MessageBox]::Show($confirmText, "Conferma - Clean", 'YesNo', 'Question')
            if ($confirm -ne 'Yes') { return }
            Invoke-WouCleanGuiAction -CategoryIds $selected -Mode 'Execute' -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "CLEAN_CLICK_ERROR Mode=Execute Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Clean failed: $($_.Exception.Message)" } catch { }
        }
    })

    $dlg.ShowDialog() | Out-Null
}


function Add-WouSoftwareCheckboxSection {
    <#
      TASK RC2 (fix stabilizzazione): promossa a TOP-LEVEL - era nidificata
      dentro Show-WouSoftwareDialog e riferiva implicitamente $listPanel.
      BUG REALE TROVATO SU WINDOWS: "Termine 'Add-WouSoftwareCheckboxSection'
      non riconosciuto" - chiamata da dentro l'-OnComplete INLINE (mai
      GetNewClosure()) di Invoke-WouSoftwareRefresh, essa stessa funzione
      nidificata che ritorna subito - stesso identico meccanismo gia'
      documentato e risolto in TASK 21B-B (Invoke-WouMaintenanceGuiAction).
      $ListPanel ora passato ESPLICITAMENTE come parametro, mai implicito.
    #>
    param($ListPanel, [string]$HeaderText, [object[]]$Entries, [string]$Kind)
    if ($Entries.Count -eq 0) { return }
    $header = New-Object System.Windows.Controls.TextBlock
    $header.Text = $HeaderText
    $header.FontWeight = 'Bold'
    $header.Margin = '0,10,0,4'
    $header.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextPrimary')
    [void]$ListPanel.Children.Add($header)
    foreach ($entry in $Entries) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.SetResourceReference([System.Windows.Controls.CheckBox]::ForegroundProperty, 'WouTextPrimary')
        $badgeText = if ($entry.PSObject.Properties.Name -contains 'Badge' -and $entry.Badge) { " [$($entry.Badge)]" } else { '' }
        # TASK 21B-F: le app GIA' installate ora sono selezionabili SE
        # WinOpt sa rimuoverle in modo affidabile (Test-WouSoftwareRemovable,
        # backend - stessa decisione deterministica usata per rifiutare un
        # tentativo di rimozione non sicuro). Mai un tentativo "best effort"
        # su cio' che non e' certo - il Dev Stack (Windows Feature) resta
        # sempre non rimovibile da questa GUI in questa versione.
        $removable = Test-WouSoftwareRemovable -CatalogEntry $entry
        $statusText = switch ($entry.Status) {
            'Installed'    { if ($removable) { 'Installato' } else { 'Installato - non rimovibile' } }
            'NotInstalled' { 'Non installato' }
            default        { 'Sconosciuto' }
        }
        # TASK RC2 (miglioria UX) + TASK 1.1 RC5 (fix reale, dark mode:
        # "Installato"/"Non installato" poco distinguibili, mai
        # affidarsi al solo grassetto): lo stato riceve un colore
        # SEMANTICO oltre al peso - Installato = WouSuccess (verde)
        # + Bold, Installato non rimovibile = WouAccent (azzurro) +
        # Bold (comunque "attivo", ma non rimuovibile da qui), Non
        # installato = WouTextSecondary (testo attenuato, nessun
        # allarme). Content di una CheckBox WPF accetta qualunque
        # oggetto (non solo stringhe), quindi costruiamo un TextBlock
        # con piu' Run: solo il Run dello STATO riceve
        # colore/FontWeight dedicati, il resto (nome/categoria/badge)
        # resta al colore di testo normale.
        $contentBlock = New-Object System.Windows.Controls.TextBlock
        $runPrefix = New-Object System.Windows.Documents.Run("$($entry.Name) ($($entry.Category)) - ")
        $runPrefix.SetResourceReference([System.Windows.Documents.Run]::ForegroundProperty, 'WouTextPrimary')
        $runStatus = New-Object System.Windows.Documents.Run($statusText)
        $statusResourceKey = switch ($entry.Status) {
            'Installed'    { if ($removable) { 'WouSuccess' } else { 'WouAccent' } }
            'NotInstalled' { 'WouTextSecondary' }
            default        { 'WouTextSecondary' }
        }
        $runStatus.SetResourceReference([System.Windows.Documents.Run]::ForegroundProperty, $statusResourceKey)
        if ($entry.Status -eq 'Installed') { $runStatus.FontWeight = 'Bold' }
        $runSuffix = New-Object System.Windows.Documents.Run($badgeText)
        $runSuffix.SetResourceReference([System.Windows.Documents.Run]::ForegroundProperty, 'WouTextSecondary')
        [void]$contentBlock.Inlines.Add($runPrefix)
        [void]$contentBlock.Inlines.Add($runStatus)
        [void]$contentBlock.Inlines.Add($runSuffix)
        $cb.Content = $contentBlock
        if ($entry.PSObject.Properties.Name -contains 'Description' -and $entry.Description) { $cb.ToolTip = $entry.Description }
        $cb.Margin = '4,2,0,2'
        $cb.IsEnabled = (($entry.Status -eq 'NotInstalled') -or ($entry.Status -eq 'Installed' -and $removable))
        $tagObj = [PSCustomObject]@{ Kind = $Kind; Entry = $entry; Removable = $removable }
        $cb.Tag = $tagObj
        [void]$ListPanel.Children.Add($cb)
    }
}


function Invoke-WouSoftwareRefresh {
    <#
      TASK RC2 (fix stabilizzazione): promossa a TOP-LEVEL - era
      nidificata dentro Show-WouSoftwareDialog. Chiamata anche da dentro
      -OnComplete di Invoke-WouGuiActionAsync (contesto detached, sia il
      proprio refresh sia dopo l'installazione) - una funzione nidificata
      non e' risolvibile in modo affidabile da quel contesto (stesso
      meccanismo di Add-WouSoftwareCheckboxSection sopra). Tutti i
      controlli passati esplicitamente come parametri, mai impliciti.
    #>
    param($ListPanel, $DlgProgress, $DialogWindow, $OutputControl)

    $ListPanel.Children.Clear()
    $onCompleteBlock = {
        param($SwResult)
        if ($null -eq $SwResult) {
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Impossibile aggiornare lo stato del catalogo. [Mostra dettagli] -> log tecnico."
            return
        }
        Add-WouSoftwareCheckboxSection -ListPanel $ListPanel -HeaderText 'Software' -Entries @($SwResult.Catalog) -Kind 'Software'
        Add-WouSoftwareCheckboxSection -ListPanel $ListPanel -HeaderText 'Dev Stack' -Entries @($SwResult.DevStack) -Kind 'DevStack'
        # TASK 1.1 RC5 (fix reale, bug reale Windows: la lista risultava
        # vuota dopo il refresh post-installazione, pur con
        # Add-WouSoftwareCheckboxSection gia' eseguita con successo -
        # confermato dal messaggio "Stato aggiornato: ..." comunque
        # scritto subito dopo) - UpdateLayout() esplicito forza WPF a
        # ricalcolare immediatamente layout/arrange del pannello dopo le
        # modifiche multiple a Children, invece di affidarsi al
        # prossimo ciclo naturale di rendering (che in un contesto
        # "callback dentro callback" - refresh invocato da dentro
        # l'-OnComplete di installazione, essa stessa un'operazione
        # async completata sul thread UI tramite il timer - puo'
        # arrivare in ritardo o non arrivare visibilmente).
        try { $ListPanel.UpdateLayout() } catch { }
        Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Stato aggiornato: $(@($SwResult.Catalog).Count) programmi, $(@($SwResult.DevStack).Count) voci Dev Stack."
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label 'Software: aggiornamento stato' -ProgressTextControl $DlgProgress `
        -RequiredScripts @('Domains\SoftwareManager.ps1') -ScriptBlock {
        $catalog = @(Get-WouSoftwareCatalogWithStatus)
        $devStack = @(Get-WouDevStackCatalog | ForEach-Object {
            $status = Get-WouWindowsFeatureStatus -FeatureName $_.WindowsFeature
            $mapped = if ($status -eq 'Enabled') { 'Installed' } elseif ($status -eq 'Disabled') { 'NotInstalled' } else { 'Unknown' }
            $_ | Add-Member -NotePropertyName Status -NotePropertyValue $mapped -PassThru -Force
        })
        return [PSCustomObject]@{ Catalog = $catalog; DevStack = $devStack }
    } -OnComplete $onCompleteBlock
}


function Get-WouSoftwareDialogContext {
    <#
      TASK 1.1 SPRINT FINALE (fix reale refresh Software WPF) - lettura
      sicura dello STATE OBJECT ESPLICITO ($Script:WOU_SOFTWARE_DIALOG_CONTEXT,
      popolato da Show-WouSoftwareDialog) - $null se il dialog non e'
      aperto (chiuso mentre un'operazione era ancora in corso, o mai
      aperto). Punto di lettura UNICO, mai un accesso diretto sparso nel
      resto del file.
    #>
    return $Script:WOU_SOFTWARE_DIALOG_CONTEXT
}


function Get-WouSoftwareSelectedCheckboxes {
    <# Promossa a TOP-LEVEL (era nidificata dentro Show-WouSoftwareDialog)
       - legge il ListPanel REALE dal context map, mai da una variabile
       di scope catturata. #>
    $ctx = Get-WouSoftwareDialogContext
    if (-not $ctx) { return @() }
    return @($ctx.ListPanel.Children | Where-Object { $_ -is [System.Windows.Controls.CheckBox] -and $_.IsChecked -eq $true })
}


function Invoke-WouSoftwareContextRefresh {
    <#
      Refresh che legge SEMPRE i controlli WPF reali dal context map -
      mai da una catena di .GetNewClosure() a piu' livelli (root cause
      del "Impossibile trovare la proprieta' 'Dispatcher'/'Children'"
      osservato su Windows reale: $DialogWindow/$ListPanel risultavano
      (null) quando il refresh veniva chiamato da dentro
      installOnComplete/uninstallOnComplete, gia' essi stessi eseguiti
      da un contesto detached). Se il dialog e' stato chiuso nel
      frattempo (context = $null), non fa nulla - silenziosamente, mai
      un errore per un dialog che l'utente ha gia' chiuso.
    #>
    $ctx = Get-WouSoftwareDialogContext
    if (-not $ctx) { return }
    Invoke-WouSoftwareRefresh -ListPanel $ctx.ListPanel -DlgProgress $ctx.DlgProgress -DialogWindow $ctx.DialogWindow -OutputControl $ctx.OutputControl
}


function Write-WouSoftwareContextOutput {
    <# Scrittura nell'OutputBox del dialog Software - legge i controlli
       REALI dal context map, stesso principio di
       Invoke-WouSoftwareContextRefresh. #>
    param([string]$Text)
    $ctx = Get-WouSoftwareDialogContext
    if (-not $ctx) { return }
    Write-WouDialogOutput -DialogWindow $ctx.DialogWindow -OutputControl $ctx.OutputControl -Text $Text
}


function Show-WouSoftwareDialog {
    <#
      TASK 21B-A: dialog secondario Software - installazione reale dalla
      GUI (prima assente: BtnSoftware si limitava a mostrare testo).
      Usa ESCLUSIVAMENTE il backend Domains\SoftwareManager.ps1 gia'
      esistente (Get-WouSoftwareCatalogWithStatus, Install-WouSoftwareItems,
      Get-WouDevStackCatalog, Install-WouDevStackItem) - nessuna nuova
      logica di installazione qui, solo orchestrazione GUI.

      Costruzione dell'elenco selezionabile: CheckBox create
      DINAMICAMENTE con .Tag=CatalogEntry, MAI un binding WPF diretto su
      proprieta' di un oggetto PSCustomObject - coerente con il resto del
      file (che non usa binding da nessuna parte, sempre manipolazione
      diretta dei controlli) e piu' affidabile di una colonna a
      checkbox in griglia legata per binding, pattern mai verificato in
      questo progetto.

      Usa Invoke-WouGuiActionAsync con -ProgressTextControl (TASK 21B)
      per un indicatore di progresso proprio del dialog, stesso
      meccanismo async validato (RequiredScripts/ContextVariables/state
      map/timer/cleanup/error boundary tutti invariati).
    #>
    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - Software" MinHeight="520" MinWidth="600"
        WindowStartupLocation="CenterOwner" Background="{DynamicResource WouBackground}">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="Software" FontSize="18" FontWeight="Bold" Margin="0,0,0,8"/>
    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
      <StackPanel Name="SoftwareListPanel"/>
    </ScrollViewer>
    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,8,0,0">
      <TextBlock Name="SoftwareProgressText" Foreground="DarkOrange" VerticalAlignment="Center"/>
    </StackPanel>
    <StackPanel Grid.Row="3" Orientation="Horizontal" Margin="0,4,0,0">
      <Button Name="BtnSoftwareRefresh" Content="Aggiorna stato" Width="130" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnSoftwareInstall" Content="Installa selezionati" Width="150" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnSoftwareUninstall" Content="Rimuovi selezionati" Width="150" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnSoftwareUpgradeAll" Content="Aggiorna app" Width="130" Height="28"/>
    </StackPanel>
    <TextBox Grid.Row="4" Name="SoftwareOutputBox" MinHeight="90" MaxHeight="150" Margin="0,8,0,0" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"/>
  </Grid>
</Window>
'@
    $dlgReader = New-Object System.Xml.XmlNodeReader $dlgXaml
    $dlg = [Windows.Markup.XamlReader]::Load($dlgReader)
    $dlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON } } catch { }
    $dlg.ResizeMode = [System.Windows.ResizeMode]::CanResize
    # TASK FINAL POLISH (requisito esplicito): il dialog Software deve
    # aprirsi gia' alla dimensione corretta per mostrare comodamente
    # tutta la lista, i pulsanti e l'output, senza richiedere un resize
    # manuale - stessa tecnica gia' validata per la Home (Measure con
    # vincoli infiniti, poi clamp alla WorkArea reale), mai fullscreen.
    $swDesiredWidth = 780
    $swDesiredHeight = 860
    try {
        $dlg.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
        if ($dlg.DesiredSize.Width -gt 400 -and $dlg.DesiredSize.Width -lt 2000) { $swDesiredWidth = $dlg.DesiredSize.Width }
        if ($dlg.DesiredSize.Height -gt 300 -and $dlg.DesiredSize.Height -lt 2000) { $swDesiredHeight = $dlg.DesiredSize.Height }
    } catch { }
    try {
        $swWorkArea = [System.Windows.SystemParameters]::WorkArea
        if ($swWorkArea.Width -gt 0 -and $swWorkArea.Height -gt 0) {
            $dlg.Width = [Math]::Min($swDesiredWidth, $swWorkArea.Width * 0.95)
            $dlg.Height = [Math]::Min($swDesiredHeight, $swWorkArea.Height * 0.95)
        } else {
            $dlg.Width = $swDesiredWidth
            $dlg.Height = $swDesiredHeight
        }
    } catch {
        $dlg.Width = $swDesiredWidth
        $dlg.Height = $swDesiredHeight
    }
    # TASK 1.1 FINAL UI PASS: i dialog secondari sono finestre SEPARATE
    # (root distinte dell'albero visivo) - DynamicResource non si
    # propaga automaticamente da $window.Resources anche se "Owned" -
    # si riusa la STESSA ResourceDictionary gia' risolta per il tema
    # corrente (mai una nuova istanza/una copia), cosi' un eventuale
    # cambio tema futuro resterebbe coerente ovunque.
    if ($window.Resources.MergedDictionaries.Count -gt 0) {
        foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }
    }

    $listPanel   = $dlg.FindName('SoftwareListPanel')
    $dlgProgress = $dlg.FindName('SoftwareProgressText')
    $dlgOutput   = $dlg.FindName('SoftwareOutputBox')
    $btnRefresh  = $dlg.FindName('BtnSoftwareRefresh')
    $btnInstall  = $dlg.FindName('BtnSoftwareInstall')
    $btnUninstall = $dlg.FindName('BtnSoftwareUninstall')
    $btnUpgradeAll = $dlg.FindName('BtnSoftwareUpgradeAll')

    # Fix reale refresh Software WPF (TASK 1.1 SPRINT FINALE): i
    # controlli REALI vengono salvati QUI, in una mappa a scope di
    # SCRIPT - ogni chiamata successiva (dai click handler sincroni E dai
    # callback detached installOnComplete/uninstallOnComplete) legge da
    # QUESTA mappa, mai da una catena di .GetNewClosure() a piu' livelli.
    $Script:WOU_SOFTWARE_DIALOG_CONTEXT = [PSCustomObject]@{
        ListPanel     = $listPanel
        DlgProgress   = $dlgProgress
        DialogWindow  = $dlg
        OutputControl = $dlgOutput
    }
    $dlg.Add_Closed({ $Script:WOU_SOFTWARE_DIALOG_CONTEXT = $null })


    $btnRefresh.Add_Click({
        try { Invoke-WouSoftwareContextRefresh }
        catch { Write-WouSoftwareContextOutput -Text "Operazione non completata. [Mostra dettagli] -> log tecnico." }
    })

    $btnInstall.Add_Click({
        try {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_INSTALL_CLICK"
            $selected = @(Get-WouSoftwareSelectedCheckboxes | Where-Object { $_.Tag.Entry.Status -eq 'NotInstalled' })
            if ($selected.Count -eq 0) {
                Write-WouSoftwareContextOutput -Text "Nessuna app da installare selezionata."
                return
            }
            $names = ($selected | ForEach-Object { $_.Tag.Entry.Name }) -join ', '
            $confirm = [System.Windows.MessageBox]::Show(
                "Installare i seguenti elementi?`n`n$names",
                "Conferma installazione", 'YesNo', 'Question')
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_INSTALL_CONFIRM Result=$confirm"
            if ($confirm -ne 'Yes') { return }

            $softwareEntries = @($selected | Where-Object { $_.Tag.Kind -eq 'Software' } | ForEach-Object { $_.Tag.Entry })
            $devStackEntries = @($selected | Where-Object { $_.Tag.Kind -eq 'DevStack' } | ForEach-Object { $_.Tag.Entry })

            # ROOT CAUSE ESATTA del "LogsRoot='' " REALE su Windows (TASK
            # RC2, fix mirato): leggere $Script:WOU_LOGS_ROOT DIRETTAMENTE
            # dentro un blocco chiuso con .GetNewClosure() puo' restituire
            # uno snapshot VUOTO. Fix: catturato in una variabile LOCALE
            # PRIMA della chiusura del blocco, con guardia esplicita e log
            # dedicato.
            $logsRootLocal = $Script:WOU_LOGS_ROOT
            if ([string]::IsNullOrEmpty($logsRootLocal)) {
                throw "btnInstall: `$Script:WOU_LOGS_ROOT e' null o vuoto - impossibile procedere senza una cartella log valida."
            }
            Write-WouLog -LogsRoot $logsRootLocal -Level 'INFO' -Message "SOFTWARE_INSTALL_LOGSROOT Value=$logsRootLocal"

            # TASK 1.1 SPRINT FINALE (fix reale refresh Software WPF): il
            # refresh post-installazione ora legge SEMPRE i controlli WPF
            # reali dal context map ($Script:WOU_SOFTWARE_DIALOG_CONTEXT,
            # popolato da Show-WouSoftwareDialog), mai da una catena di
            # .GetNewClosure() a piu' livelli - root cause del
            # "Impossibile trovare la proprieta' 'Dispatcher'/'Children'"
            # osservato su Windows reale.
            $installOnComplete = {
                param($InstallResults)
                Write-WouLog -LogsRoot $logsRootLocal -Level 'INFO' -Message "SOFTWARE_INSTALL_REFRESH"
                if ($null -eq $InstallResults) {
                    Write-WouSoftwareContextOutput -Text "Installazione non completata. [Mostra dettagli] -> log tecnico."
                    Invoke-WouSoftwareContextRefresh
                    return
                }
                $lines = New-Object System.Collections.Generic.List[string]
                $anyReboot = $false
                foreach ($r in @($InstallResults)) {
                    $marker = switch ($r.Outcome) {
                        'Installed'         { '[OK]' }
                        'AlreadyInstalled'  { '[=]' }
                        'RebootRequired'    { $anyReboot = $true; '[RIAVVIO NECESSARIO]' }
                        'Failed'            { '[FALLITO]' }
                        'NotAvailable'      { '[NON DISPONIBILE]' }
                        default             { '[?]' }
                    }
                    $errText = if ($r.ErrorMessage) { " - $($r.ErrorMessage)" } else { '' }
                    $lines.Add("$marker $($r.Id): $($r.Outcome)$errText")
                }
                if ($anyReboot) { $lines.Add(""); $lines.Add("Almeno un'installazione richiede un riavvio per completarsi - nessun riavvio e' stato eseguito automaticamente.") }
                Write-WouSoftwareContextOutput -Text ($lines -join "`r`n")
                Invoke-WouSoftwareContextRefresh
            }.GetNewClosure()

            Write-WouLog -LogsRoot $logsRootLocal -Level 'INFO' -Message "SOFTWARE_INSTALL_BEFORE_ASYNC"
            Invoke-WouGuiActionAsync -Label 'Software: installazione' -ProgressTextControl $dlgProgress `
                -RequiredScripts @('Domains\SoftwareManager.ps1', 'State\ActionHistory.ps1', 'Logs\Logging.ps1') `
                -ContextVariables @{ WOU_HISTORY_ROOT = $Script:WOU_HISTORY_ROOT; WOU_LOGS_ROOT = $logsRootLocal; SoftwareEntries = $softwareEntries; DevStackEntries = $devStackEntries } `
                -ScriptBlock {
                Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_INSTALL_WORKER_START"
                $results = @()
                if (@($SoftwareEntries).Count -gt 0) { $results += @(Install-WouSoftwareItems -CatalogEntries $SoftwareEntries) }
                foreach ($de in @($DevStackEntries)) { $results += (Install-WouDevStackItem -CatalogEntry $de) }
                foreach ($r in $results) {
                    Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_INSTALL_RESULT Id=$($r.Id) Outcome=$($r.Outcome)"
                    Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Domain 'Software' -Action $r.Id -Outcome $r.Outcome -RebootRequired ($r.Outcome -eq 'RebootRequired')) | Out-Null
                }
                return $results
            } -OnComplete $installOnComplete
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "SOFTWARE_INSTALL_ONERROR Error=$($_.Exception.Message)" } catch { }
            Write-WouSoftwareContextOutput -Text "Operazione non completata. [Mostra dettagli] -> log tecnico."
        }
    })

    $btnUninstall.Add_Click({
        try {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_CLICK"
            # Solo checkbox riferite ad app GIA' installate (e quindi gia'
            # filtrate come rimovibili in fase di costruzione - checkbox
            # disabilitata per le non rimovibili, mai selezionabile).
            $selected = @(Get-WouSoftwareSelectedCheckboxes | Where-Object { $_.Tag.Entry.Status -eq 'Installed' -and $_.Tag.Removable -eq $true })
            if ($selected.Count -eq 0) {
                Write-WouSoftwareContextOutput -Text "Nessuna app rimovibile selezionata."
                return
            }
            $names = ($selected | ForEach-Object { $_.Tag.Entry.Name }) -join "`n  - "
            $confirm = [System.Windows.MessageBox]::Show(
                "Stai per rimuovere:`n`n  - $names`n`nContinuare?",
                "Conferma rimozione", 'YesNo', 'Warning')
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_CONFIRM Result=$confirm"
            if ($confirm -ne 'Yes') { return }

            $softwareEntries = @($selected | Where-Object { $_.Tag.Kind -eq 'Software' } | ForEach-Object { $_.Tag.Entry })

            # ROOT CAUSE ESATTA del "LogsRoot='' " REALE su Windows - vedi
            # spiegazione completa nell'analogo commento sopra (handler di
            # BtnSoftwareInstall) - stessa correzione applicata qui.
            $logsRootLocal = $Script:WOU_LOGS_ROOT
            if ([string]::IsNullOrEmpty($logsRootLocal)) {
                throw "btnUninstall: `$Script:WOU_LOGS_ROOT e' null o vuoto - impossibile procedere senza una cartella log valida."
            }
            Write-WouLog -LogsRoot $logsRootLocal -Level 'INFO' -Message "SOFTWARE_UNINSTALL_LOGSROOT Value=$logsRootLocal"

            # TASK 1.1 SPRINT FINALE (fix reale refresh Software WPF) -
            # vedi spiegazione completa nell'analogo commento sopra
            # (handler di BtnSoftwareInstall).
            $uninstallOnComplete = {
                param($UninstallResults)
                Write-WouLog -LogsRoot $logsRootLocal -Level 'INFO' -Message "SOFTWARE_UNINSTALL_REFRESH"
                if ($null -eq $UninstallResults) {
                    Write-WouSoftwareContextOutput -Text "Rimozione non completata. [Mostra dettagli] -> log tecnico."
                    Invoke-WouSoftwareContextRefresh
                    return
                }
                $lines = New-Object System.Collections.Generic.List[string]
                $anyReboot = $false
                foreach ($r in @($UninstallResults)) {
                    $marker = switch ($r.Outcome) {
                        'Removed'         { '[OK]' }
                        'NotInstalled'    { '[=]' }
                        'RebootRequired'  { $anyReboot = $true; '[RIAVVIO NECESSARIO]' }
                        'StillInstalled'  { '[NON RIMOSSO]' }
                        'UninstallFailed' { '[FALLITO]' }
                        'NonRemovable'    { '[NON RIMOVIBILE]' }
                        'RequiresUserContext' { '[RICHIEDE CONTESTO UTENTE]' }
                        default           { '[?]' }
                    }
                    $errText = if ($r.ErrorMessage) { " - $($r.ErrorMessage)" } else { '' }
                    $lines.Add("$marker $($r.Id): $($r.Outcome)$errText")
                }
                if ($anyReboot) { $lines.Add(""); $lines.Add("Almeno una rimozione richiede un riavvio per completarsi - nessun riavvio e' stato eseguito automaticamente.") }
                Write-WouSoftwareContextOutput -Text ($lines -join "`r`n")
                Invoke-WouSoftwareContextRefresh
            }.GetNewClosure()

            Write-WouLog -LogsRoot $logsRootLocal -Level 'INFO' -Message "SOFTWARE_UNINSTALL_BEFORE_ASYNC"
            Invoke-WouGuiActionAsync -Label 'Software: rimozione' -ProgressTextControl $dlgProgress `
                -RequiredScripts @('Domains\SoftwareManager.ps1', 'State\ActionHistory.ps1', 'Logs\Logging.ps1') `
                -ContextVariables @{ WOU_HISTORY_ROOT = $Script:WOU_HISTORY_ROOT; WOU_LOGS_ROOT = $logsRootLocal; SoftwareEntries = $softwareEntries } `
                -ScriptBlock {
                Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_WORKER_START"
                $results = @(Uninstall-WouSoftwareItems -CatalogEntries $SoftwareEntries)
                foreach ($r in $results) {
                    Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_RESULT Id=$($r.Id) Outcome=$($r.Outcome)"
                    Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'SoftwareUninstall' -Domain 'Software' -Action $r.Id -Outcome $r.Outcome -RebootRequired ($r.Outcome -eq 'RebootRequired')) | Out-Null
                }
                return $results
            } -OnComplete $uninstallOnComplete
        } catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "SOFTWARE_UNINSTALL_ONERROR Error=$($_.Exception.Message)" } catch { }
            Write-WouSoftwareContextOutput -Text "Operazione non completata. [Mostra dettagli] -> log tecnico."
        }
    })

    $btnUpgradeAll.Add_Click({
        try {
            $confirm = [System.Windows.MessageBox]::Show(
                "Aggiornare i pacchetti installati tramite winget (winget upgrade --all --source winget)?",
                "Conferma aggiornamento app", 'YesNo', 'Question')
            if ($confirm -ne 'Yes') { return }
            $logsRootLocal = $Script:WOU_LOGS_ROOT
            $upgradeOnComplete = {
                param($UpResult)
                if ($null -eq $UpResult) {
                    Write-WouSoftwareContextOutput -Text "Aggiornamento app non completato. [Mostra dettagli] -> log tecnico."
                    return
                }
                Write-WouSoftwareContextOutput -Text "Aggiornamento app (winget): Outcome=$($UpResult.Outcome) (ExitCode=$($UpResult.ExitCode))`r`n$($UpResult.Output)"
                Invoke-WouSoftwareContextRefresh
            }.GetNewClosure()
            Invoke-WouGuiActionAsync -Label 'Software: aggiornamento app' -ProgressTextControl $dlgProgress `
                -RequiredScripts @('Domains\SoftwareManager.ps1', 'Logs\Logging.ps1') `
                -ContextVariables @{ WOU_LOGS_ROOT = $logsRootLocal } `
                -ScriptBlock {
                    return (Invoke-WouSoftwareUpgradeAll)
                } -OnComplete $upgradeOnComplete
        } catch {
            Write-WouSoftwareContextOutput -Text "Operazione non completata. [Mostra dettagli] -> log tecnico."
        }
    })

    Invoke-WouSoftwareContextRefresh
    $dlg.ShowDialog() | Out-Null
}


($window.FindName('BtnOptimizePerf')).Add_Click({
    try { Invoke-WouGuiOptimize -TargetProfile 'PERFORMANCE' }
    catch { Write-WouOutput -Text "[Optimize PERFORMANCE] Operazione non completata. [Mostra dettagli] -> log tecnico." }
})
($window.FindName('BtnOptimizeBal')).Add_Click({
    try { Invoke-WouGuiOptimize -TargetProfile 'BALANCED' }
    catch { Write-WouOutput -Text "[Optimize BALANCED] Operazione non completata. [Mostra dettagli] -> log tecnico." }
})
($window.FindName('BtnOptimizeAgg')).Add_Click({
    try { Invoke-WouGuiOptimize -TargetProfile 'AGGRESSIVE' }
    catch { Write-WouOutput -Text "[Optimize AGGRESSIVE] Operazione non completata. [Mostra dettagli] -> log tecnico." }
})

($window.FindName('BtnWinUiuxApply')).Add_Click({
    Invoke-WouGuiActionAsync -Label 'Windows UIUX APPLY' -RequiredScripts @('Domains\WindowsUIUXDomain.ps1') `
        -ContextVariables @{ WOU_STATE_PATH = $Script:WOU_STATE_PATH; WOU_ADOPTION_ROOT = $Script:WOU_ADOPTION_ROOT } `
        -ScriptBlock {
        $r = Invoke-WouWindowsUIUXApply -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT
        return "Result=$($r.Result) PlanOutcome=$($r.PlanOutcome)"
    }
})
($window.FindName('BtnWinUiuxRevert')).Add_Click({
    Invoke-WouGuiActionAsync -Label 'Windows UIUX REVERT' -RequiredScripts @('Domains\WindowsUIUXDomain.ps1') `
        -ContextVariables @{ WOU_STATE_PATH = $Script:WOU_STATE_PATH; WOU_ADOPTION_ROOT = $Script:WOU_ADOPTION_ROOT } `
        -ScriptBlock {
        $r = Invoke-WouWindowsUIUXRevert -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT
        return "Result=$($r.Result) PlanOutcome=$($r.PlanOutcome)"
    }
})
($window.FindName('BtnEdgeUiuxApply')).Add_Click({
    . (Join-Path $Script:WOU_ROOT 'Domains\EdgeUIUXDomain.ps1')
    if (Test-WouEdgeProcessRunning) {
        $c = [System.Windows.MessageBox]::Show("Microsoft Edge e' in esecuzione. Chiuderlo manualmente e' consigliato. Procedere comunque?", "Attenzione", 'YesNo', 'Warning')
        if ($c -ne 'Yes') { return }
    }
    Invoke-WouGuiActionAsync -Label 'Edge UIUX APPLY' -RequiredScripts @('Domains\EdgeUIUXDomain.ps1') `
        -ContextVariables @{ WOU_STATE_PATH = $Script:WOU_STATE_PATH; WOU_ADOPTION_ROOT = $Script:WOU_ADOPTION_ROOT } `
        -ScriptBlock {
        $r = Invoke-WouEdgeUIUXApply -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT -AllowWithEdgeRunning
        return "Result=$($r.Result) PlanOutcome=$($r.PlanOutcome)"
    }
})
($window.FindName('BtnEdgeUiuxRevert')).Add_Click({
    . (Join-Path $Script:WOU_ROOT 'Domains\EdgeUIUXDomain.ps1')
    if (Test-WouEdgeProcessRunning) {
        $c = [System.Windows.MessageBox]::Show("Microsoft Edge e' in esecuzione. Chiuderlo manualmente e' consigliato. Procedere comunque?", "Attenzione", 'YesNo', 'Warning')
        if ($c -ne 'Yes') { return }
    }
    Invoke-WouGuiActionAsync -Label 'Edge UIUX REVERT' -RequiredScripts @('Domains\EdgeUIUXDomain.ps1') `
        -ContextVariables @{ WOU_STATE_PATH = $Script:WOU_STATE_PATH; WOU_ADOPTION_ROOT = $Script:WOU_ADOPTION_ROOT } `
        -ScriptBlock {
        $r = Invoke-WouEdgeUIUXRevert -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT -AllowWithEdgeRunning
        return "Result=$($r.Result) PlanOutcome=$($r.PlanOutcome)"
    }
})

# ─────────────────────────────────────────────────────────────────────────
# TASK 1.1-A - Firefox: GUI TEMPORANEA (coerenza con Edge, minimo
# necessario per testarlo su Windows reale - NON un restyling). Nessun
# popup autonomo del vecchio pacchetto: un solo MessageBox di conferma
# (stesso stile di Edge, "in esecuzione"), il resto passa per l'output
# WinOpt standard.
# ─────────────────────────────────────────────────────────────────────────
($window.FindName('BtnFirefoxStatus')).Add_Click({
    . (Join-Path $Script:WOU_ROOT 'Domains\FirefoxDomain.ps1')
    Invoke-WouGuiActionAsync -Label 'Firefox STATUS' -RequiredScripts @('Domains\FirefoxDomain.ps1') `
        -ContextVariables @{ WOU_ROOT = $Script:WOU_ROOT } `
        -ScriptBlock {
        $verify = Test-WouFirefoxVerify -WouRoot $WOU_ROOT
        $titleLine = switch ($verify.Overall) {
            'Ok' { 'Firefox - Stato: OK' }
            'Error' { 'Firefox - Stato: Errore' }
            default { 'Firefox - Stato: Attenzione' }
        }
        $lines = @($titleLine, '')
        foreach ($row in $verify.Rows) {
            $marker = if ($row.State -eq 'OK') { '' } else { " [$($row.State)]" }
            $lines += "$($row.Item): $($row.Detail)$marker"
        }
        return ($lines -join "`r`n")
    } -OnComplete {
        param($StatusResult)
        # TASK 1.1 FINAL UI PASS (fix reale): Firefox STATUS e' read-only
        # (non scrive History) - il risultato va comunque mostrato
        # nell'area di output corrente della Home, mai lasciato solo nel
        # log tecnico nascosto dietro "Mostra dettagli".
        if ($StatusResult) {
            Update-WouCurrentOutput -Text $StatusResult
        } else {
            Update-WouCurrentOutput -Text "Firefox STATUS non ha prodotto un risultato leggibile. Vedi 'Mostra dettagli' per il log tecnico."
        }
        Write-WouOutput -Text $StatusResult
    }
})
($window.FindName('BtnFirefoxApply')).Add_Click({
    . (Join-Path $Script:WOU_ROOT 'Domains\FirefoxDomain.ps1')
    if (Test-WouFirefoxProcessRunning) {
        $c = [System.Windows.MessageBox]::Show("Firefox e' in esecuzione e verra' chiuso per applicare la configurazione. Continuare?", "Attenzione", 'YesNo', 'Warning')
        if ($c -ne 'Yes') { return }
    }
    Invoke-WouGuiActionAsync -Label 'Firefox APPLY' -RequiredScripts @('Domains\FirefoxDomain.ps1', 'Domains\SoftwareManager.ps1', 'State\ActionHistory.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_ROOT = $Script:WOU_ROOT; WOU_STATE_DATA_ROOT = $Script:WOU_STATE_DATA_ROOT; WOU_HISTORY_ROOT = $Script:WOU_HISTORY_ROOT; WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT } `
        -ScriptBlock {
        Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "FIREFOX_APPLY_WORKER_START"
        $r = Invoke-WouFirefoxApply -WouRoot $WOU_ROOT -StateRoot $WOU_STATE_DATA_ROOT
        Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "FIREFOX_APPLY_RESULT Result=$($r.Result)"
        Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'FirefoxApply' -Domain 'Firefox' -Action 'Apply' -Outcome $r.Result) | Out-Null
        # TASK 3.1.5 fix - bug reale verificato su Windows reale: Apply
        # falliva con "NoProfile" su fresh install (Firefox installato
        # ma mai avviato, quindi senza profilo utente ancora creato) -
        # dopo aver avviato Firefox una volta, Apply funzionava
        # correttamente. Non e' un errore tecnico del dominio (che gia'
        # riconosce correttamente la condizione) - solo un messaggio
        # GUI poco chiaro ("Result=NoProfile - ...") che sembrava un
        # bug. Messaggio esplicito, mai classificato come errore.
        if ($r.Result -eq 'NoProfile') {
            return "Firefox e' installato ma non e' ancora stato inizializzato.`r`nApri Firefox almeno una volta, chiudilo e premi nuovamente Applica."
        }
        return "Result=$($r.Result)$(if ($r.Reason) { " - $($r.Reason)" })"
    }
})
($window.FindName('BtnFirefoxRevert')).Add_Click({
    . (Join-Path $Script:WOU_ROOT 'Domains\FirefoxDomain.ps1')
    if (Test-WouFirefoxProcessRunning) {
        $c = [System.Windows.MessageBox]::Show("Firefox e' in esecuzione e verra' chiuso per ripristinare la configurazione precedente. Continuare?", "Attenzione", 'YesNo', 'Warning')
        if ($c -ne 'Yes') { return }
    }
    Invoke-WouGuiActionAsync -Label 'Firefox REVERT' -RequiredScripts @('Domains\FirefoxDomain.ps1', 'State\ActionHistory.ps1', 'Logs\Logging.ps1') `
        -ContextVariables @{ WOU_STATE_DATA_ROOT = $Script:WOU_STATE_DATA_ROOT; WOU_HISTORY_ROOT = $Script:WOU_HISTORY_ROOT; WOU_LOGS_ROOT = $Script:WOU_LOGS_ROOT } `
        -ScriptBlock {
        Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "FIREFOX_REVERT_WORKER_START"
        $r = Invoke-WouFirefoxRevert -StateRoot $WOU_STATE_DATA_ROOT
        Write-WouLog -LogsRoot $WOU_LOGS_ROOT -Level 'INFO' -Message "FIREFOX_REVERT_RESULT Result=$($r.Result)"
        Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'FirefoxRevert' -Domain 'Firefox' -Action 'Revert' -Outcome $r.Result) | Out-Null
        # TASK 3.1.5 fix - stesso principio di Firefox APPLY: NoProfile
        # non e' un errore tecnico, e' l'assenza del profilo utente.
        if ($r.Result -eq 'NoProfile') {
            return "Firefox e' installato ma non e' ancora stato inizializzato.`r`nApri Firefox almeno una volta, chiudilo e premi nuovamente Applica."
        }
        return "Result=$($r.Result)$(if ($r.Reason) { " - $($r.Reason)" })"
    }
})

($window.FindName('BtnSoftware')).Add_Click({
    try { Show-WouSoftwareDialog }
    catch { Write-WouOutput -Text "Software: operazione non completata. [Mostra dettagli] -> log tecnico." }
})

($window.FindName('BtnQuickCheck')).Add_Click({
    Invoke-WouGuiActionAsync -Label 'Quick Check' -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1') -ScriptBlock {
        return (Invoke-WouDiagnostics -Mode Quick)
    } -OnComplete {
        param($QuickCheckDiag)
        # TASK 1.1 FINAL UI PASS (fix reale, stessa causa di Firefox
        # STATUS): Quick Check e' read-only, non scrive History - il
        # risultato va comunque mostrato nell'area di output corrente.
        if ($null -eq $QuickCheckDiag) { Write-WouOutput -Text "Quick Check: operazione non completata. [Mostra dettagli] -> log tecnico."; return }
        $c = $QuickCheckDiag.Summary.Counts
        $lines = @("OK=$($c.OK) Info=$($c.Info) Warning=$($c.Warning) Error=$($c.Error) Critical=$($c.Critical)")
        foreach ($cat in $QuickCheckDiag.Summary.CategoryStatus) { $lines += "  $(if ($cat.Status -eq 'OK') {'OK'} else {'!!'})  $($cat.Category): $($cat.Status)" }
        # TASK 3.1.5 fix - bug reale: per sapere QUALE evento avesse
        # causato un Warning EventLog serviva PowerShell manuale -
        # Format-WouFindingDetail espone il dettaglio gia' raccolto
        # (mai una nuova diagnosi/collector duplicato).
        foreach ($f in $QuickCheckDiag.Findings) { $lines += (Format-WouFindingDetail -Finding $f -Recommendations $QuickCheckDiag.Recommendations) }
        $QuickCheckResult = ($lines -join "`r`n")
        Update-WouCurrentOutput -Text "Quick Check`r`n`r`n$QuickCheckResult"
        Write-WouOutput -Text $QuickCheckResult
    }
})
($window.FindName('BtnFullAudit')).Add_Click({
    Invoke-WouGuiActionAsync -Label 'Full Audit' -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1') -ScriptBlock {
        return (Invoke-WouDiagnostics -Mode Full)
    } -OnComplete {
        param($FullAuditDiag)
        if ($null -eq $FullAuditDiag) { Write-WouOutput -Text "Full Audit: operazione non completata. [Mostra dettagli] -> log tecnico."; return }
        $c = $FullAuditDiag.Summary.Counts
        $lines = @("OK=$($c.OK) Info=$($c.Info) Warning=$($c.Warning) Error=$($c.Error) Critical=$($c.Critical)  ($($FullAuditDiag.Collectors.Count) collector)")
        foreach ($cat in $FullAuditDiag.Summary.CategoryStatus) { $lines += "  $(if ($cat.Status -eq 'OK') {'OK'} else {'!!'})  $($cat.Category): $($cat.Status)" }
        foreach ($f in $FullAuditDiag.Findings) { $lines += (Format-WouFindingDetail -Finding $f -Recommendations $FullAuditDiag.Recommendations) }
        $FullAuditResult = ($lines -join "`r`n")
        Update-WouCurrentOutput -Text "Full Audit`r`n`r`n$FullAuditResult"
        Write-WouOutput -Text $FullAuditResult
    }
})
($window.FindName('BtnMemoryDiagnostic')).Add_Click({ Invoke-WouMemoryDiagnosticGuiAction })
($window.FindName('BtnExportReport')).Add_Click({ Invoke-WouExportReportGuiAction -ProgressTextControl $progressText })

function Add-WouMaintenanceActionRow {
    <#
      TASK RC2 (fix stabilizzazione): promossa a TOP-LEVEL - era
      nidificata dentro Show-WouMaintenanceDialog. BUG REALE TROVATO SU
      WINDOWS: "Impossibile recuperare la variabile $listPanel perche'
      non e' stata impostata" - chiamata da dentro l'-OnComplete INLINE
      (mai .GetNewClosure()) di Invoke-WouMaintenanceRefresh, essa stessa
      funzione nidificata che ritorna subito - stesso identico
      meccanismo gia' documentato e risolto per Invoke-WouMaintenanceGuiAction
      (TASK 21B-B) e ora anche per Software (TASK RC2). $ListPanel
      passato ESPLICITAMENTE come parametro, mai implicito.

      Il pulsante "Esegui" per-riga continua a usare [scriptblock]::Create()
      con ActionId incorporato come testo letterale - INVARIATO, gia'
      validato su Windows reale (TASK 21B-B) - nessun tocco a quella parte.
    #>
    param($ListPanel, $ActionEntry, [bool]$Justified, [string]$ReasonText)

    $rowPanel = New-Object System.Windows.Controls.StackPanel
    $rowPanel.Orientation = 'Horizontal'
    $rowPanel.Margin = '4,3,0,3'

    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = 'Esegui'
    $btn.Width = 80
    $btn.Height = 24
    $btn.Margin = '0,0,10,0'

    $label = New-Object System.Windows.Controls.TextBlock
    $rebootText = if ($ActionEntry.RequiresReboot) { ' - Reboot possibile' } else { '' }
    $justifiedText = if ($Justified) { '(consigliata)' } else { '' }
    $label.Text = "[$($ActionEntry.Id)] $($ActionEntry.Title)  -  RiskLevel=$($ActionEntry.RiskLevel) TimeClass=$($ActionEntry.TimeClass)$rebootText $justifiedText"
    $label.VerticalAlignment = 'Center'
    $label.TextWrapping = 'Wrap'
    $label.Width = 520
    # TASK 1.1 RC5 (fix reale, dark mode: descrizioni quasi invisibili) -
    # SetResourceReference collega la DynamicResource esplicitamente,
    # mai un'attesa passiva sull'ereditarieta' dello stile implicito -
    # garantisce lo stesso risultato di Foreground="{DynamicResource
    # WouTextPrimary}" nel XAML, anche per controlli creati via
    # New-Object (mai un colore statico che non seguirebbe un cambio
    # tema).
    $label.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextPrimary')

    $btn.Add_Click([scriptblock]::Create("Invoke-WouMaintenanceButtonClick -ActionId '$($ActionEntry.Id.Replace("'", "''"))'"))

    [void]$rowPanel.Children.Add($btn)
    [void]$rowPanel.Children.Add($label)
    [void]$ListPanel.Children.Add($rowPanel)
}


function Invoke-WouMaintenanceRefresh {
    <#
      TASK RC2 (fix dopo log Windows reale) - promossa a TOP-LEVEL. Il
      log reale mostrava "Impossibile chiamare un metodo su
      un'espressione con valore null" DOPO ASYNC_STEP_5_WORKER_COMPLETED
      (worker backend completa correttamente, il fallimento e' SOLO nel
      callback WPF) - nonostante il precedente fix (.GetNewClosure() su
      un blocco DEFINITO DENTRO una funzione NIDIFICATA, catturando
      variabili di un livello ANCORA PIU' esterno tramite una catena a
      DUE livelli: Show-WouMaintenanceDialog -> Invoke-WouMaintenanceRefresh
      -> blocco). Questo NON e' il pattern gia' validato per Deep Verify/
      Clean/OneDrive/Software (dove .GetNewClosure() cattura parametri
      RICEVUTI ESPLICITAMENTE da una funzione TOP-LEVEL, un solo livello).
      Fix: stessa architettura ORMAI CONSOLIDATA - funzione TOP-LEVEL,
      $ListPanel/$DlgProgress/$DialogWindow/$OutputControl ricevuti come
      PARAMETRI ESPLICITI (mai una catena di scope a piu' livelli).

      Logging diagnostico dettagliato aggiunto su richiesta esplicita,
      PRIMA di ogni accesso a un controllo WPF - se questo problema
      dovesse mai ripresentarsi, il log tecnico dira' ESATTAMENTE quale
      controllo/valore era null, non solo il messaggio generico di
      PowerShell.
    #>
    param($ListPanel, $DlgProgress, $DialogWindow, $OutputControl)

    # TASK RC2 (FAST CLOSE) - ROOT CAUSE ESATTA del "LogsRoot e' una
    # stringa vuota": leggere $Script:WOU_LOGS_ROOT DIRETTAMENTE dentro
    # un blocco chiuso con .GetNewClosure() puo' restituire uno snapshot
    # VUOTO (confermato ora su Windows reale - stesso identico problema
    # presente ANCHE in Invoke-WouMaintenanceGuiAction, ma li' mascherato
    # da un try/catch silenzioso attorno a ogni Write-WouLog, quindi mai
    # visibile come ASYNC_ONCOMPLETE_EXCEPTION). Fix: $Script:WOU_LOGS_ROOT
    # catturato in una variabile LOCALE PRIMA della chiusura del blocco -
    # le variabili locali SONO catturate correttamente da GetNewClosure()
    # (stesso principio gia' usato per $DialogWindow/$OutputControl/
    # $ListPanel, tutti parametri) - mai piu' una lettura diretta di
    # $Script: dentro il blocco stesso. Guardia esplicita: LogsRoot non
    # deve mai essere null o vuoto.
    $logsRoot = $Script:WOU_LOGS_ROOT
    if ([string]::IsNullOrEmpty($logsRoot)) {
        throw "Invoke-WouMaintenanceRefresh: `$Script:WOU_LOGS_ROOT e' null o vuoto - impossibile procedere senza una cartella log valida."
    }
    Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_LOGSROOT Value=$logsRoot"

    Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_CONTROL dlg=$(if ($DialogWindow) { 'non-null' } else { 'NULL' }) listPanel=$(if ($ListPanel) { 'non-null' } else { 'NULL' }) output=$(if ($OutputControl) { 'non-null' } else { 'NULL' })"
    $ListPanel.Children.Clear()

    $onCompleteBlock = {
        param($MaintState)
        Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_ONCOMPLETE_ENTER"
        Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_CONTROL dlg=$(if ($DialogWindow) { 'non-null' } else { 'NULL' }) listPanel=$(if ($ListPanel) { 'non-null' } else { 'NULL' }) output=$(if ($OutputControl) { 'non-null' } else { 'NULL' })"
        Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_RESULT result=$(if ($MaintState) { 'non-null' } else { 'NULL' })"

        if ($null -eq $MaintState) {
            Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text "Impossibile completare la diagnosi. [Mostra dettagli] -> log tecnico."
            return
        }
        $Script:__WouMaintenanceDiag = $MaintState.Diag
        $available = @($MaintState.Available)
        $catalog = @($MaintState.Catalog)
        Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_RESULT Diag=$(if ($MaintState.Diag) { 'non-null' } else { 'NULL' }) Available=$($available.Count) Catalog=$($catalog.Count)"

        Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_BUILD_ROWS_START"
        $header1 = New-Object System.Windows.Controls.TextBlock
        $header1.Text = 'Consigliate'
        $header1.FontWeight = 'Bold'
        $header1.Margin = '0,4,0,4'
        $header1.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextPrimary')
        [void]$ListPanel.Children.Add($header1)
        if ($available.Count -eq 0) {
            $noneText = New-Object System.Windows.Controls.TextBlock
            $noneText.Text = 'NoActionRequired - nessuna azione risulta necessaria in base alla diagnosi attuale.'
            $noneText.Margin = '4,0,0,4'
            $noneText.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextSecondary')
            [void]$ListPanel.Children.Add($noneText)
        } else {
            foreach ($a in $available) { Add-WouMaintenanceActionRow -ListPanel $ListPanel -ActionEntry $a.ActionEntry -Justified $true -ReasonText $a.Reason }
        }

        $header2 = New-Object System.Windows.Controls.TextBlock
        $header2.Text = 'Advanced'
        $header2.FontWeight = 'Bold'
        $header2.Margin = '0,14,0,4'
        $header2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextPrimary')
        [void]$ListPanel.Children.Add($header2)
        foreach ($entry in $catalog) {
            $isJustified = [bool]($available | Where-Object { $_.ActionEntry.Id -eq $entry.Id })
            Add-WouMaintenanceActionRow -ListPanel $ListPanel -ActionEntry $entry -Justified $isJustified -ReasonText $null
        }
        Write-WouLog -LogsRoot $logsRoot -Level 'INFO' -Message "MAINT_REFRESH_BUILD_ROWS_END"

        $c = $MaintState.Diag.Summary.Counts
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("Diagnosi completata: OK=$($c.OK) Info=$($c.Info) Warning=$($c.Warning) Error=$($c.Error) Critical=$($c.Critical)")

        # TASK 3.1.2 micro-fix - bug reale verificato su Windows reale:
        # i Finding esistevano gia' (visibili nel report HTML/JSON, gia'
        # prodotti da Invoke-WouDiagnostics), ma "Mostra dettagli" non li
        # mostrava mai - solo il conteggio aggregato veniva scritto qui.
        # Riusa ESCLUSIVAMENTE $MaintState.Diag.Findings/.Recommendations
        # (gia' prodotti sopra, nessuna nuova diagnosi/raccolta dati) -
        # stesso principio gia' applicato a Full Audit (BtnFullAudit).
        $findings = @($MaintState.Diag.Findings)
        if ($findings.Count -eq 0) {
            $lines.Add("")
            $lines.Add("Nessuna anomalia da mostrare.")
        } else {
            $recommendations = @($MaintState.Diag.Recommendations)
            $lines.Add("")
            foreach ($f in $findings) {
                # TASK 3.1.5 fix - Format-WouFindingDetail sostituisce il
                # JSON grezzo (ConvertTo-Json) usato in 3.1.2: per un
                # Finding EventLog produce un formato tabellare leggibile
                # (TimeCreated | LogName | ProviderName | EventId |
                # Level) invece di una riga JSON compressa illeggibile -
                # stessa funzione condivisa gia' usata da Quick Check/
                # Full Audit, mai duplicata.
                $lines.Add((Format-WouFindingDetail -Finding $f -Recommendations $recommendations))
                $lines.Add("")
            }
        }
        Write-WouDialogOutput -DialogWindow $DialogWindow -OutputControl $OutputControl -Text ($lines -join "`r`n")
    }.GetNewClosure()

    Invoke-WouGuiActionAsync -Label 'Maintenance: diagnosi' -ProgressTextControl $DlgProgress `
        -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1') -ScriptBlock {
        $diag = Invoke-WouDiagnostics -Mode Full
        $available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $diag)
        $catalog = @(Get-WouMaintenanceActionCatalog)
        return [PSCustomObject]@{ Diag = $diag; Available = $available; Catalog = $catalog }
    } -OnComplete $onCompleteBlock
}


function Show-WouStartupOptimizerDialog {
    <#
      TASK 3.4.0 - Dialog interattivo Startup Optimizer v2: mostra tutte le
      voci di avvio (Run, Cartella Avvio, MSIX StartupTask). Le voci protette
      (sicurezza/driver) sono disabilitate e non modificabili; l'utente puo'
      attivare/disattivare singole voci (sempre reversibile via StartupApproved/
      State, mai cancellazione) oppure lanciare "Disattiva consigliati".
    #>
    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - Startup Optimizer" Height="560" Width="680"
        WindowStartupLocation="CenterOwner" Background="{DynamicResource WouBackground}">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="Startup Optimizer (Avvio automatico)" FontSize="18" FontWeight="Bold" Margin="0,0,0,4"/>
    <TextBlock Grid.Row="1" Text="Spunta = Attivo all'avvio | Deselezionato = Disattivato (mai cancellato). Driver e sicurezza sono protetti." FontSize="12" Margin="0,0,0,8"/>
    <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto">
      <StackPanel Name="StartupListPanel"/>
    </ScrollViewer>
    <StackPanel Grid.Row="3" Orientation="Horizontal" Margin="0,8,0,0">
      <Button Name="BtnStartupApply" Content="Applica selezione" Width="150" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnStartupAuto" Content="Disattiva consigliati" Width="160" Height="28" Margin="0,0,8,0"/>
      <TextBlock Name="StartupProgressText" Foreground="DarkOrange" VerticalAlignment="Center"/>
    </StackPanel>
    <TextBox Grid.Row="4" Name="StartupOutputBox" Height="110" Margin="0,8,0,0" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"/>
  </Grid>
</Window>
'@
    $dlgReader = New-Object System.Xml.XmlNodeReader $dlgXaml
    $dlg = [Windows.Markup.XamlReader]::Load($dlgReader)
    $dlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON } } catch { }
    if ($window.Resources.MergedDictionaries.Count -gt 0) {
        foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }
    }

    $listPanel   = $dlg.FindName('StartupListPanel')
    $btnApply    = $dlg.FindName('BtnStartupApply')
    $btnAuto     = $dlg.FindName('BtnStartupAuto')
    $dlgProgress = $dlg.FindName('StartupProgressText')
    $dlgOutput   = $dlg.FindName('StartupOutputBox')

    $entries = @(Get-WouStartupEntries -IncludeExtended)
    foreach ($entry in $entries) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $srcTag = switch ($entry.SourceType) { 'StartupFolder' { 'Cartella' }; 'MsixStartupTask' { 'MSIX' }; default { 'Run' } }
        $extra = if ($entry.Protected) { ' [Protetto]' } elseif ($entry.Candidate) { ' [Consigliato OFF]' } else { '' }
        $cb.Content = "[$srcTag] $($entry.Name)$extra"
        $cb.ToolTip = "$($entry.Command)"
        $cb.IsChecked = ($entry.Status -eq 'Enabled')
        $cb.IsEnabled = (-not $entry.Protected) -and ($entry.Status -in @('Enabled', 'Disabled'))
        $cb.Tag = $entry
        $cb.Margin = '4,2,0,2'
        $cb.SetResourceReference([System.Windows.Controls.CheckBox]::ForegroundProperty, 'WouTextPrimary')
        [void]$listPanel.Children.Add($cb)
    }
    Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Rilevate $($entries.Count) voci di avvio (Run + Cartella Avvio + MSIX)."

    $btnApply.Add_Click({
        try {
            $changes = @()
            foreach ($cb in @($listPanel.Children | Where-Object { $_ -is [System.Windows.Controls.CheckBox] -and $_.IsEnabled })) {
                $e = $cb.Tag
                $desired = if ($cb.IsChecked -eq $true) { 'Enabled' } else { 'Disabled' }
                if ($desired -ne $e.Status) {
                    $changes += [PSCustomObject]@{ Entry = $e; Desired = $desired }
                }
            }
            if ($changes.Count -eq 0) {
                Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Nessuna modifica selezionata."
                return
            }
            $confirm = [System.Windows.MessageBox]::Show("Applicare $($changes.Count) modifiche allo stato di avvio (reversibili in ogni momento)?", "Conferma - Startup Optimizer", 'YesNo', 'Question')
            if ($confirm -ne 'Yes') { return }
            $lines = New-Object System.Collections.Generic.List[string]
            foreach ($c in $changes) {
                $res = Set-WouStartupEntryState -Entry $c.Entry -DesiredState $c.Desired
                if ($res.Outcome -eq $c.Desired) { $c.Entry.Status = $c.Desired }
                $lines.Add("  $($res.Name): $($res.Outcome)$(if ($res.ErrorMessage) { ' - ' + $res.ErrorMessage })")
            }
            Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text ("Modifiche completate:`r`n" + ($lines -join "`r`n"))
        } catch {
            Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Startup Optimizer: $($_.Exception.Message)"
        }
    })

    $btnAuto.Add_Click({
        try { Invoke-WouStartupOptimizerGuiAction -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress }
        catch { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Startup Optimizer: $($_.Exception.Message)" }
    })

    $dlg.ShowDialog() | Out-Null
}


function Show-WouMaintenanceDialog {
    <#
      TASK 21B-B: dialog secondario Maintenance - rende le 8 action
      REALMENTE eseguibili dalla GUI (prima: solo elenco testuale,
      nessun modo di lanciarle). Usa ESCLUSIVAMENTE il backend
      Maintenance\MaintenanceEngine.ps1/Actions.ps1 gia' esistente
      (Get-WouMaintenanceActionCatalog, Get-WouAvailableActionsForDiagnostics,
      Invoke-WouMaintenanceActionManual) - nessuna nuova logica di
      esecuzione qui, solo orchestrazione GUI. CanAutoRun resta sempre
      false: ogni azione richiede SEMPRE una conferma esplicita in questo
      dialog PRIMA di essere eseguita (mai un click diretto = esecuzione).

      Stesso pattern gia' validato su Windows reale per il dialog
      Software (TASK 21B-A): righe costruite dinamicamente (mai un
      binding WPF), Invoke-WouGuiActionAsync con -ProgressTextControl
      proprio del dialog, -OnComplete per l'aggiornamento UI thread-safe.
    #>
    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - Repair / Maintenance" MinHeight="520" MinWidth="720"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize" Background="{DynamicResource WouBackground}">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="Repair / Maintenance" FontSize="18" FontWeight="Bold" Margin="0,0,0,8"/>
    <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
      <StackPanel Name="MaintenanceListPanel"/>
    </ScrollViewer>
    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,8,0,0">
      <TextBlock Name="MaintenanceProgressText" Foreground="DarkOrange" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <Button Name="BtnMaintenanceRefresh" Content="Aggiorna diagnosi" Width="150" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnDeepVerify" Content="Deep Verify" Width="150" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnClean" Content="Clean" Width="150" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnAppxDebloat" Content="AppX Debloat" Width="120" Height="28" Margin="0,0,8,0"/>
      <Button Name="BtnStartupOptimizer" Content="Startup" Width="90" Height="28"/>
    </StackPanel>
    <TextBox Grid.Row="3" Name="MaintenanceOutputBox" MinHeight="90" MaxHeight="150" Margin="0,8,0,0" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"/>
  </Grid>
</Window>
'@
    $dlgReader = New-Object System.Xml.XmlNodeReader $dlgXaml
    $dlg = [Windows.Markup.XamlReader]::Load($dlgReader)
    $dlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON } } catch { }
    # TASK T37/Maintenance sizing fix (requisito esplicito): dimensione
    # calcolata sul contenuto reale (Measure), poi limitata alla
    # WorkArea - stessa tecnica gia' validata con successo per il
    # dialog Software, mai fullscreen. La lista azioni (Row 1, "*")
    # riceve quasi tutta l'altezza disponibile; l'output resta compatto
    # (MinHeight/MaxHeight dichiarati sopra nello XAML).
    $maintDesiredWidth = 820
    $maintDesiredHeight = 820
    try {
        $dlg.Measure([System.Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
        if ($dlg.DesiredSize.Width -gt 400 -and $dlg.DesiredSize.Width -lt 2000) { $maintDesiredWidth = $dlg.DesiredSize.Width }
        if ($dlg.DesiredSize.Height -gt 300 -and $dlg.DesiredSize.Height -lt 2000) { $maintDesiredHeight = $dlg.DesiredSize.Height }
    } catch { }
    try {
        $maintWorkArea = [System.Windows.SystemParameters]::WorkArea
        if ($maintWorkArea.Width -gt 0 -and $maintWorkArea.Height -gt 0) {
            $dlg.Width = [Math]::Min($maintDesiredWidth, $maintWorkArea.Width * 0.95)
            $dlg.Height = [Math]::Min($maintDesiredHeight, $maintWorkArea.Height * 0.95)
        } else {
            $dlg.Width = $maintDesiredWidth
            $dlg.Height = $maintDesiredHeight
        }
    } catch {
        $dlg.Width = $maintDesiredWidth
        $dlg.Height = $maintDesiredHeight
    }
    # TASK 1.1 FINAL UI PASS: i dialog secondari sono finestre SEPARATE
    # (root distinte dell'albero visivo) - DynamicResource non si
    # propaga automaticamente da $window.Resources anche se "Owned" -
    # si riusa la STESSA ResourceDictionary gia' risolta per il tema
    # corrente (mai una nuova istanza/una copia), cosi' un eventuale
    # cambio tema futuro resterebbe coerente ovunque.
    if ($window.Resources.MergedDictionaries.Count -gt 0) {
        foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }
    }

    $listPanel   = $dlg.FindName('MaintenanceListPanel')
    $dlgProgress = $dlg.FindName('MaintenanceProgressText')
    $dlgOutput   = $dlg.FindName('MaintenanceOutputBox')
    $btnRefresh  = $dlg.FindName('BtnMaintenanceRefresh')
    $btnDeepVerify = $dlg.FindName('BtnDeepVerify')
    $btnClean = $dlg.FindName('BtnClean')

    $Script:__WouMaintenanceDiag = $null
    $Script:WOU_MAINT_DLG          = $dlg
    $Script:WOU_MAINT_DLG_OUTPUT   = $dlgOutput
    $Script:WOU_MAINT_DLG_PROGRESS = $dlgProgress

    $btnRefresh.Add_Click({
        try { Invoke-WouMaintenanceRefresh -ListPanel $listPanel -DlgProgress $dlgProgress -DialogWindow $dlg -OutputControl $dlgOutput }
        catch { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Operazione non completata. [Mostra dettagli] -> log tecnico." }
    })

    $btnDeepVerify.Add_Click({
        try { Invoke-WouDeepVerifyGuiAction -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress }
        catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "DEEPVERIFY_CLICK_ERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Deep Verify: operazione non completata. [Mostra dettagli] -> log tecnico." } catch { }
        }
    })

    $btnClean.Add_Click({
        try { Show-WouCleanDialog }
        catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "CLEAN_DIALOG_ERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Clean: operazione non completata. [Mostra dettagli] -> log tecnico." } catch { }
        }
    })

    $btnAppxDebloat = $dlg.FindName('BtnAppxDebloat')
    $btnAppxDebloat.Add_Click({
        try { Invoke-WouAppxDebloatGuiAction -DialogWindow $dlg -OutputControl $dlgOutput -ProgressTextControl $dlgProgress }
        catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "APPXDEBLOAT_CLICK_ERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "AppX Debloat: operazione non completata. [Mostra dettagli] -> log tecnico." } catch { }
        }
    })

    $btnStartupOptimizer = $dlg.FindName('BtnStartupOptimizer')
    $btnStartupOptimizer.Add_Click({
        try { Show-WouStartupOptimizerDialog }
        catch {
            try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "STARTUPOPT_CLICK_ERROR Error=$($_.Exception.Message)" } catch { }
            try { Write-WouDialogOutput -DialogWindow $dlg -OutputControl $dlgOutput -Text "Startup Optimizer: operazione non completata. [Mostra dettagli] -> log tecnico." } catch { }
        }
    })

    Invoke-WouMaintenanceRefresh -ListPanel $listPanel -DlgProgress $dlgProgress -DialogWindow $dlg -OutputControl $dlgOutput
    $dlg.ShowDialog() | Out-Null
}


($window.FindName('BtnMaintenance')).Add_Click({
    try { Show-WouMaintenanceDialog }
    catch { Write-WouOutput -Text "Maintenance: operazione non completata. [Mostra dettagli] -> log tecnico." }
})

($window.FindName('BtnOneDrive')).Add_Click({
    try { Show-WouOneDriveDialog }
    catch { Write-WouOutput -Text "OneDrive: operazione non completata. [Mostra dettagli] -> log tecnico." }
})

function Get-WouHistoryFormattedLines {
    <#
      TASK 1.1 RC5 GUI REPAIR: logica di lettura/formattazione ISOLATA
      dalla presentazione (mai duplicata) - ritorna solo le righe
      leggibili, non scrive mai output essa stessa. Riusata da
      Show-WouHistoryDialog (l'unico punto che la presenta).
    #>
    . (Join-Path $Script:WOU_ROOT 'State\ActionHistory.ps1')
    $entries = @(Get-WouHistoryEntriesSorted -Root $Script:WOU_HISTORY_ROOT -Last 20)
    if ($entries.Count -eq 0) {
        return @("Nessuna cronologia disponibile.")
    }

    # TASK RC2 (fix stabilizzazione): semantica onesta di reversibilita'
    # - mai un generico "rollback" universale. UIUX e' effettivamente
    # reversibile (APPLY/REVERT dello stesso dominio). Un cambio di
    # profilo non e' un "rollback automatico": si seleziona un altro
    # profilo. Software/Maintenance/Clean sono solo storicizzati
    # (History-only), nessun comando di rollback eseguibile per loro.
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($e in $entries) {
        try {
            $propNames = @($e.PSObject.Properties.Name)
            $opType = if ($propNames -contains 'OperationType') { $e.OperationType } else { '(sconosciuto)' }
            $action = if ($propNames -contains 'Action') { $e.Action } else { '(sconosciuto)' }
            $outcome = if ($propNames -contains 'Outcome') { $e.Outcome } else { '(sconosciuto)' }
            $reversibility = switch ($opType) {
                'UIUXApply'         { 'Reversible: usa REVERT dallo stesso dominio' }
                'UIUXRevert'        { 'Reversible: usa APPLY dallo stesso dominio' }
                'ProfileTransition' { 'Non un rollback automatico: seleziona un altro profilo per cambiare stato' }
                'SoftwareInstall'   { 'History-only (nessun rollback automatico)' }
                'MaintenanceAction' { 'History-only (nessun rollback automatico)' }
                'Clean'             { 'History-only (nessun rollback automatico)' }
                default             { 'History-only (nessun rollback automatico)' }
            }
            $tsDisplay = Get-WouHistoryEntryTimestampDisplay -Entry $e
            $lines.Add("[$tsDisplay] $opType - $action`: $outcome`n  $reversibility")
        } catch {
            $lines.Add("(entry non leggibile - dettagli nel log tecnico)")
        }
    }
    return $lines
}

function Show-WouHistoryDialog {
    <#
      TASK 1.1 RC5 GUI REPAIR (fix reale: premendo "History" non si
      apriva alcuna finestra - la versione precedente scriveva solo
      nell'output della Home, indistinguibile per l'utente da un click
      che non fa nulla). Ora un vero dialog secondario, coerente con
      Software/Maintenance/OneDrive/Clean - stesso pattern di tema/
      creazione/merge delle risorse. "NON creare un secondo sistema
      History": la lettura/formattazione resta in Get-WouHistoryFormattedLines,
      chiamata da qui una volta sola - il pulsante "Cronologia" sotto
      "Cosa ho fatto" apre lo STESSO dialog, mai una duplicazione.
    #>
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "HISTORY_CLICK_ENTER"

    [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - Cronologia" Height="560" Width="640"
        WindowStartupLocation="CenterOwner" Background="{DynamicResource WouBackground}">
  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="Cronologia" FontSize="18" FontWeight="Bold" Margin="0,0,0,8"/>
    <TextBox Grid.Row="1" Name="HistoryOutputBox" IsReadOnly="True" TextWrapping="Wrap"
             VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="11"/>
    <Button Grid.Row="2" Name="BtnHistoryClose" Content="Chiudi" Width="100" Height="28"
            Margin="0,8,0,0" HorizontalAlignment="Right"/>
  </Grid>
</Window>
'@
    $dlgReader = New-Object System.Xml.XmlNodeReader $dlgXaml
    $dlg = [Windows.Markup.XamlReader]::Load($dlgReader)
    $dlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON } } catch { }
    foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }

    $historyOutputBox = $dlg.FindName('HistoryOutputBox')
    $btnHistoryClose = $dlg.FindName('BtnHistoryClose')
    $btnHistoryClose.Add_Click({ $dlg.Close() }.GetNewClosure())

    try {
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "HISTORY_LOAD_START"
        $lines = @(Get-WouHistoryFormattedLines)
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "HISTORY_LOAD_RESULT Count=$($lines.Count)"
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "HISTORY_DIALOG_BUILD"
        $historyOutputBox.Text = ($lines -join "`r`n`r`n")
    } catch {
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "HISTORY_ERROR Error=$($_.Exception.Message)" } catch { }
        $historyOutputBox.Text = "Cronologia: operazione non completata. Vedi il log tecnico per i dettagli."
    }

    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "HISTORY_DIALOG_SHOW"
    $dlg.ShowDialog() | Out-Null
}

($window.FindName('BtnHistory')).Add_Click({ Show-WouHistoryDialog })

($window.FindName('BtnCronologia')).Add_Click({ Show-WouHistoryDialog })
($window.FindName('BtnApriLog')).Add_Click({
    # TASK 1.1 ULTIMO PASS UI (requisito esplicito): apre il VERO file di
    # log tecnico della sessione corrente (stesso path/funzione usati da
    # Write-WouLog, mai un percorso inventato) con l'app predefinita di
    # Windows - mai una cartella generica. Se il file non esiste ancora
    # (nessun log scritto in questa sessione), messaggio user-friendly.
    try {
        . (Join-Path $Script:WOU_ROOT 'Logs\Logging.ps1')
        $logPath = Get-WouLogFilePath -LogsRoot $Script:WOU_LOGS_ROOT -Kind 'Technical'
        if (Test-Path -LiteralPath $logPath) {
            Start-Process -FilePath $logPath
        } else {
            Write-WouOutput -Text "Nessun file di log ancora disponibile per questa sessione."
        }
    } catch {
        try { Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "OPEN_LOG_ERROR Error=$($_.Exception.Message)" } catch { }
        Write-WouOutput -Text "Impossibile aprire il file di log. [Mostra dettagli] -> log tecnico."
    }
})

($window.FindName('BtnAbout')).Add_Click({
    # TASK FINAL POLISH (requisito esplicito): accesso discreto
    # "Informazioni" - un piccolo dialog, mai un dialog enorme -
    # riusa la stessa logica di apertura log gia' validata per "Apri
    # log", aggiunge "Apri cartella WinOpt" (Start-Process sulla root
    # reale, mai un percorso inventato).
    [xml]$aboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinOpt - Informazioni" Height="220" Width="360"
        WindowStartupLocation="CenterOwner" ResizeMode="NoResize" Background="{DynamicResource WouBackground}">
  <Grid Margin="16">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Name="AboutTitle" FontSize="16" FontWeight="Bold" Margin="0,0,0,4"/>
    <TextBlock Grid.Row="1" Text="Windows Optimization &amp; Maintenance" Margin="0,0,0,2"/>
    <TextBlock Grid.Row="2" Text="Windows 11 / PowerShell 5.1" Foreground="{DynamicResource WouTextSecondary}" Margin="0,0,0,10"/>
    <StackPanel Grid.Row="4" Orientation="Horizontal" HorizontalAlignment="Right">
      <Button Name="BtnAboutLog" Content="Apri log" Width="90" Height="26" Margin="0,0,8,0"/>
      <Button Name="BtnAboutFolder" Content="Apri cartella" Width="100" Height="26" Margin="0,0,8,0"/>
      <Button Name="BtnAboutClose" Content="Chiudi" Width="80" Height="26"/>
    </StackPanel>
  </Grid>
</Window>
'@
    $aboutReader = New-Object System.Xml.XmlNodeReader $aboutXaml
    $aboutDlg = [Windows.Markup.XamlReader]::Load($aboutReader)
    $aboutDlg.Owner = $window
    try { if ($Script:WOU_APP_ICON) { $aboutDlg.Icon = $Script:WOU_APP_ICON } } catch { }
    foreach ($rd in $window.Resources.MergedDictionaries) { $aboutDlg.Resources.MergedDictionaries.Add($rd) }
    ($aboutDlg.FindName('AboutTitle')).Text = "WinOpt $(Get-WouVersion -RootPath $Script:WOU_ROOT)"
    ($aboutDlg.FindName('BtnAboutClose')).Add_Click({ $aboutDlg.Close() }.GetNewClosure())
    ($aboutDlg.FindName('BtnAboutLog')).Add_Click({
        try {
            . (Join-Path $Script:WOU_ROOT 'Logs\Logging.ps1')
            $logPath = Get-WouLogFilePath -LogsRoot $Script:WOU_LOGS_ROOT -Kind 'Technical'
            if (Test-Path -LiteralPath $logPath) { Start-Process -FilePath $logPath }
        } catch { }
    }.GetNewClosure())
    ($aboutDlg.FindName('BtnAboutFolder')).Add_Click({
        try { Start-Process -FilePath $Script:WOU_ROOT } catch { }
    }.GetNewClosure())
    $aboutDlg.ShowDialog() | Out-Null
})

Update-WouStatus

# Containment esplicito (TASK 20C): la causa reale del crash e' gia'
# corretta sopra (state object esplicito, mai una variabile locale
# referenziata da un handler asincrono detached), ma nessun errore in
# HardwareDetect - qualunque esso sia, presente o futuro - deve MAI poter
# impedire l'apertura della finestra. Update-WouHardwareSummary avvia
# solo un Runspace e ritorna subito (mai bloccante): un'eccezione qui
# indicherebbe un problema nella FASE DI AVVIO dell'async stesso (es.
# runspace non creabile), non nel lavoro di HardwareDetect vero e proprio
# (che e' comunque gia' protetto dentro Invoke-WouAsyncTick).
try {
    Update-WouHardwareSummary
} catch {
    $hardwareText.Text = 'HardwareDetect: non disponibile'
}

$window.ShowDialog() | Out-Null
